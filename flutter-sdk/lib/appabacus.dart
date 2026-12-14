import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef Properties = Map<String, dynamic>;
String _day(DateTime t) => t.toIso8601String().substring(0, 10);
int _gap(String a, String b) =>
    DateTime.parse('${a}T00:00:00Z')
        .difference(DateTime.parse('${b}T00:00:00Z'))
        .inDays;
String _uuid() {
  final random = Random.secure();
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replaceAllMapped(
    RegExp('[xy]'),
    (m) => (m[0] == 'x' ? random.nextInt(16) : 8 + random.nextInt(4))
        .toRadixString(16),
  );
}

/// Use a separate private file per app and environment. No automatic collection.
class AppAbacus {
  final Uri endpoint;
  final String writeKey;
  final String? release;
  final File file;
  final DateTime Function() clock;
  final Future<int> Function(String)? transport;
  bool _enabled = false;
  int _epoch = 0;
  Future<void> _tail = Future.value();
  HttpClient? _active;
  AppAbacus({
    required this.endpoint,
    required this.writeKey,
    required this.file,
    this.release,
    DateTime Function()? now,
    this.transport,
  }) : clock = now ?? DateTime.now {
    if (!(endpoint.scheme == 'https' ||
            (endpoint.scheme == 'http' &&
                ['localhost', '127.0.0.1'].contains(endpoint.host))) ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        writeKey.isEmpty)
      throw ArgumentError('Invalid configuration');
    if (release != null &&
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.+_() -]{0,47}$').hasMatch(release!))
      throw ArgumentError('Invalid release');
  }
  Future<void> _serial(Future<void> Function() run) {
    final next = _tail.then((_) => run());
    _tail = next.catchError((Object _) {});
    return next;
  }

  void enable() {
    _enabled = true;
  }

  Future<void> disable() {
    _enabled = false;
    _epoch++;
    _active?.close(force: true);
    return _serial(() async {
      for (final f in [file, File('${file.path}.tmp')]) {
        if (await f.exists()) await f.delete();
      }
    });
  }

  Future<void> active() => _record(r'$active', 'active');
  Future<void> flush() => _record(null, 'flush');
  Future<void> track(String code, {Properties? properties}) =>
      _record(code, 'count', properties: properties);
  Future<void> count(String code, {Properties? properties}) =>
      track(code, properties: properties);
  Future<void> usageDay(String code, int goal, {Properties? properties}) =>
      _record(code, 'days', goal: goal, properties: properties);
  Future<void> increment(String code, int goal, {Properties? properties}) =>
      _record(code, 'increment', goal: goal, properties: properties);
  Future<void> reach(
    String code,
    int step,
    int goal, {
    Properties? properties,
  }) => _record(code, 'level', goal: goal, step: step, properties: properties);

  Future<int> _send(String text) async {
    if (transport != null) return transport!(text);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    _active = client;
    try {
      final req = await client
          .postUrl(endpoint)
          .timeout(const Duration(seconds: 12));
      req.followRedirects = false;
      req.headers.contentType = ContentType.json;
      req.headers.set('X-Write-Key', writeKey);
      req.add(utf8.encode(text));
      final res = await req.close().timeout(const Duration(seconds: 12));
      return res.statusCode;
    } finally {
      client.close(force: true);
      _active = null;
    }
  }

  Future<void> _record(
    String? code,
    String kind, {
    int? step,
    int goal = 0,
    Properties? properties,
  }) async {
    if (!_enabled) return;
    final epoch = _epoch;
    final now = clock();
    final day = _day(now.toUtc());
    final snapshot = properties == null
        ? null
        : jsonDecode(jsonEncode(properties));
    await _serial(() async {
      if (!_enabled || epoch != _epoch) return;
      final Properties state = await file.exists()
          ? jsonDecode(await file.readAsString())
          : {};
      final List queue = state['queue'] ??= [];
      Future<void> save() async {
        await file.parent.create(recursive: true);
        final tmp = await File('${file.path}.tmp')
            .writeAsString(jsonEncode(state), flush: true);
        await tmp.rename(file.path);
      }

      if (code != null) {
        bool changed = true;
        final Properties report = {
          'id': _uuid(),
          'sdk': 'flutter/0.6.0',
          'day': day,
          'event': code,
          if (release != null) 'release': release,
        };
        if (kind == 'active') {
          final String? last = state['active'];
          changed = last == null || day.compareTo(last) > 0;
          if (changed) {
            if (last == null) {
              state['first'] = day;
              state['initialRelease'] = release;
            }
            report['first'] = last == null;
            report['gap'] = last == null ? 30 : min(30, _gap(day, last));
            if (state['first'] != null) {
              final age = _gap(day, state['first']);
              if ([1, 7, 30].contains(age)) {
                report['retentionDay'] = age;
                if (state['initialRelease'] != null)
                  report['initialRelease'] = state['initialRelease'];
              }
              if (age >= 30) {
                state.remove('first');
                state.remove('initialRelease');
              }
            }
            state['active'] = day;
          }
        } else {
          if (!RegExp(r'^[a-z][a-z0-9_]{0,47}$').hasMatch(code))
            throw ArgumentError('Invalid event key');
          report['dailyFirst'] = false;
          if (snapshot != null) report['properties'] = snapshot;
          if (kind != 'count') {
            if (goal < 2 ||
                goal > 1000 ||
                step != null && (step < 1 || step > goal))
              throw ArgumentError('Invalid step or goal');
            final Properties p = state['p:$code'] ??= <String, dynamic>{};
            final int old = p['step'] ?? 0;
            final next = step ?? old + 1;
            final local = _day(now.toLocal());
            changed =
                next > old &&
                next <= goal &&
                (kind != 'days' || !p.containsKey(local));
            if (changed) {
              if (kind == 'days') p[local] = true;
              if (p['ticket'] != null) report['previous'] = p['ticket'];
              report['value'] = next;
              p['step'] = next;
              p['ticket'] = report['id'];
            }
          }
        }
        if (changed) {
          if (queue.length >= 1000 || jsonEncode(report).length > 4096)
            throw StateError('Report or outbox too large');
          queue.add(report);
          await save();
        }
      }
      while (queue.isNotEmpty && epoch == _epoch) {
        final Properties head = queue.first;
        final String event = head['event'], sent = head['day'];
        if (head.containsKey('dailyFirst'))
          head['dailyFirst'] = sent.compareTo(state['d:$event'] ?? '') > 0;
        final expired = _gap(day, sent) > 30;
        final status = expired ? 410 : await _send(jsonEncode(head));
        if (epoch != _epoch) return;
        final rejected = [400, 404, 409, 410].contains(status);
        if (!rejected && (status < 200 || status >= 300))
          throw StateError('Queued for retry ($status)');
        queue.removeAt(0);
        if (!rejected && head['dailyFirst'] == true) state['d:$event'] = sent;
        if (rejected && head.containsKey('value')) {
          state.remove('p:$event');
          queue.removeWhere((r) => r['event'] == event);
        }
        await save();
        if (rejected && !expired) throw StateError('Report rejected ($status)');
      }
    });
  }
}
