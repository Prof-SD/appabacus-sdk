// AppAbacus web SDK. No dependencies, automatic page views or third-party scripts.
const iso = (date) => date.toISOString().slice(0, 10)
const localDay = (date) => [date.getFullYear(), date.getMonth() + 1, date.getDate()].join('-')
const empty = () => ({ steps: {}, outbox: [] })
const daysBetween = (day, previous) => (Date.parse(day) - Date.parse(previous)) / 86400000

// Capture a JSON snapshot before the first await so retries cannot see caller mutations.
function snapshot(properties) {
  if (properties === undefined) return
  if (!properties || Array.isArray(properties) || typeof properties !== 'object')
    throw Error('Expected event properties as key/value pairs')
  function copy(v, depth) {
    if (depth > 32) throw Error('Property value nested too deeply')
    if (v === null || typeof v === 'boolean' || typeof v === 'string' || Number.isFinite(v)) return v
    if (Array.isArray(v)) return Array.from(v, (x) => copy(x, depth + 1))
    if (v && typeof v === 'object' && [Object.prototype, null].includes(Object.getPrototypeOf(v)))
      return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, copy(x, depth + 1)]))
    throw Error('Use JSON values in properties')
  }
  const entries = Object.entries(properties)
  if (
    ![Object.prototype, null].includes(Object.getPrototypeOf(properties)) ||
    entries.some(([key]) => !key.trim() || /[\p{Cc}\p{Cs}]/u.test(key))
  )
    throw Error('Invalid event property key or object')
  if (entries.length) return Object.fromEntries(entries.map(([k, v]) => [k, copy(v, 0)]))
}

export class AppAbacus {
  constructor({
    endpoint,
    writeKey,
    namespace,
    release,
    uuid = () => globalThis.crypto.randomUUID(),
    storage,
    now = () => new Date(),
    transport = globalThis.fetch.bind(globalThis),
  }) {
    const url = new URL(endpoint)
    const local = url.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(url.hostname)
    if (
      (!local && url.protocol !== 'https:') ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      !writeKey
    )
      throw new Error('Provide a write key and an HTTPS or localhost endpoint')
    if (
      release !== undefined &&
      (typeof release !== 'string' || !/^[a-zA-Z0-9][a-zA-Z0-9.+_() -]{0,47}$/.test(release))
    )
      throw Error('Invalid app release')
    this.release = release
    this.sdk = 'javascript/0.6.0'
    this.uuid = uuid
    this.endpoint = url.href
    this.writeKey = writeKey
    this.storage = storage
    this.now = now
    this.transport = transport
    this.key = 'appabacus.v1.' + (namespace || writeKey)
    this.enabled = false
    this.serial = Promise.resolve()
    this.epoch = 0
  }
  enable() {
    this.enabled = true
  }
  disable() {
    this.enabled = false
    this.epoch++
    this.controller?.abort()
    return this._lock(() => this._storage().removeItem(this.key))
  }
  _storage() {
    return this.storage ?? globalThis.localStorage
  }
  _lock(fn) {
    const run = () => (globalThis.navigator?.locks ? globalThis.navigator.locks.request(this.key, fn) : fn())
    const task = this.serial.then(run, run)
    this.serial = task.catch(() => {})
    return task
  }
  observeActivity() {
    const onActive = () => {
      if (this.enabled && !document.hidden) this.active().catch(() => {})
    }
    onActive()
    document.addEventListener('visibilitychange', onActive)
    const timer = setInterval(onActive, 60000)
    return () => {
      clearInterval(timer)
      document.removeEventListener('visibilitychange', onActive)
    }
  }
  active() {
    return this._record('active', '$active')
  }
  usageDay(event, goal, properties) {
    return this._record('days', event, goal, undefined, properties)
  }
  increment(event, goal, properties) {
    return this._record('increment', event, goal, undefined, properties)
  }
  reach(event, step, goal, properties) {
    return this._record('level', event, goal, step, properties)
  }
  count(event, properties) {
    return this._record('count', event, undefined, undefined, properties)
  }
  track(event, properties) {
    return this.count(event, properties)
  }
  flush() {
    return this._record('flush')
  }
  async _record(kind, event, goal, step, properties) {
    if (!this.enabled) return false
    if (
      !['flush', 'active'].includes(kind) &&
      (!/^[a-z][a-z0-9_]{0,47}$/.test(event) || typeof event !== 'string')
    )
      throw Error('Invalid event key')
    const progress = ['days', 'increment', 'level'].includes(kind)
    if (progress && (!Number.isInteger(goal) || goal < 2 || goal > 1000)) throw Error('Invalid goal')
    if (kind === 'level' && (!Number.isInteger(step) || step < 1 || step > goal)) throw Error('Invalid step')
    const pairs = snapshot(properties)
    const epoch = this.epoch
    const time = this.now()
    return this._lock(async () => {
      if (!this.enabled || this.epoch !== epoch) return false
      const storage = this._storage()
      const state = JSON.parse((await storage.getItem(this.key)) || 'null') ?? empty()
      const save = () => storage.setItem(this.key, JSON.stringify(state))
      const report = { event, id: this.uuid(), sdk: this.sdk, release: this.release, day: iso(time) }
      if (pairs) report.properties = pairs
      let changed = kind !== 'flush'
      if (kind === 'active') {
        changed = !state.active || state.active < report.day
        report.first = !state.active
        if (changed) {
          // A 0.4 upgrade knows the last day but has no reliable first day.
          // Start a new measurement window without counting a new install.
          const enrolled = state.firstDay !== undefined
          if (!enrolled) state.firstDay = state.active ? null : report.day
          report.gap = enrolled && state.active ? Math.min(30, daysBetween(report.day, state.active)) : 30
          if (report.first) state.initialRelease = this.release
          const age = state.firstDay && daysBetween(report.day, state.firstDay)
          if ([1, 7, 30].includes(age)) report.retentionDay = age
          if (report.retentionDay) report.initialRelease = state.initialRelease
          if (age >= 30) {
            state.firstDay = null
            delete state.initialRelease
          }
          state.active = report.day
        }
      }
      if (progress) {
        const slot = ':' + event
        const old = state.steps[slot] ?? { value: 0, days: [], kind }
        if (old.kind !== kind) throw Error('Measurement changed. Use a new event key.')
        const next = step ?? old.value + 1
        const day = localDay(time)
        changed = next > old.value && next <= goal && (kind !== 'days' || !old.days.includes(day))
        if (changed) {
          if (kind === 'days') old.days.push(day)
          if (old.id) report.previous = old.id
          report.value = next
          state.steps[slot] = { ...old, id: report.id, value: next }
        }
      }
      if (changed) {
        // Reserve space in the payload. Finalize against acknowledged deliveries
        // in queue order so a rejected first attempt doesn't lose a participant.
        if (kind !== 'active') report.dailyFirst = false
        if (pairs && JSON.stringify(report).length > 4096) throw Error('Reports must fit in 4,096 characters')
        if (state.outbox.length >= 1000)
          throw Error('Outbox full. Call flush() before recording more events.')
        state.outbox.push(report)
        await save()
      }
      while (state.outbox.length && epoch === this.epoch) {
        const head = state.outbox[0]
        const expired = head.day < iso(new Date(time.getTime() - 30 * 86400000))
        let rejected = false
        const slot = ':' + head.event
        if (!expired) {
          if (head.dailyFirst !== undefined) head.dailyFirst = (state.participated?.[slot] ?? '') < head.day
          this.controller = new AbortController()
          const timer = setTimeout(() => this.controller.abort(), 12000)
          try {
            const response = await this.transport(this.endpoint, {
              method: 'POST',
              headers: { 'Content-Type': 'application/json', 'X-Write-Key': this.writeKey },
              referrerPolicy: 'no-referrer',
              credentials: 'omit',
              redirect: 'error',
              cache: 'no-store',
              signal: this.controller.signal,
              body: JSON.stringify(head),
            })
            rejected = [400, 404, 409, 410].includes(response.status)
            if (!response.ok && !rejected) throw Error('Report queued for retry (' + response.status + ')')
          } finally {
            clearTimeout(timer)
          }
        }
        if (epoch !== this.epoch) return false
        state.outbox.shift()
        if (!expired && !rejected && head.dailyFirst) (state.participated ??= {})[slot] = head.day
        if ((expired || rejected) && head.value) {
          delete state.steps[':' + head.event]
          state.outbox = state.outbox.filter((r) => r.event !== head.event)
        }
        await save()
        if (rejected) throw Error('Rejected report for ' + head.event + '. Check the event definition.')
      }
      return changed
    })
  }
}
