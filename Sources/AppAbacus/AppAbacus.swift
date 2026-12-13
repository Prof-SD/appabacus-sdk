import Foundation
import CryptoKit

// One client per app/environment. Only explicit calls can start reporting.
public actor AppAbacus {
    public enum Failure: Error, Equatable {
        case invalidConfiguration, invalidEvent, queueFull, rejected(Int)
    }

    struct Report: Codable, Sendable {
        let event: String
        let day: String
        let id: UUID
        var previous: UUID?
        var value: Int?
        var first: Bool?
    }

    private struct Position: Codable {
        var step = 0
        var ticket: UUID?
        var dates = Set<String>()
        var kind: String
    }

    private struct State: Codable {
        var activeDay: String?
        var positions: [String: Position] = [:]
        var queue: [Report] = []
    }

    private let file: URL
    private let transport: @Sendable (Report) async throws -> Void
    private let clock: @Sendable () -> Date
    private var state: State
    private var enabled = false
    private var sending: Task<Void, Error>?
    private var epoch = 0

    public init(endpoint: URL, writeKey: String, namespace: String? = nil) throws {
        let loopback = ["localhost", "127.0.0.1"].contains(endpoint.host ?? "")
        guard (endpoint.scheme == "https" || (endpoint.scheme == "http" && loopback)),
              !writeKey.isEmpty else { throw Failure.invalidConfiguration }
        let manager = FileManager.default
        var folder = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
            .appendingPathComponent("AppAbacus", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        let name = SHA256.hash(data: Data((namespace ?? writeKey).utf8)).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent(name+".json")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let client = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        try self.init(file: file, clock: { Date() }) { report in
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue(writeKey, forHTTPHeaderField: "X-Write-Key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(report)
            let (_, response) = try await client.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw Failure.rejected(status) }
        }
    }

    init(file: URL, clock: @escaping @Sendable () -> Date,
         transport: @escaping @Sendable (Report) async throws -> Void) throws {
        self.file = file
        self.transport = transport
        self.clock = clock
        if FileManager.default.fileExists(atPath: file.path) {
            self.state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } else {
            self.state = State()
        }
    }

    public func enable() { enabled = true }

    /// Stop sending. Pending event chains cannot safely resume from an unsent receipt.
    public func disable() throws {
        enabled = false
        epoch += 1
        sending?.cancel()
        sending = nil
        state = State()
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func save(_ next: State) throws {
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        state = next
    }

    private func date(_ now: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func utc(_ now: Date) -> String {
        date(now, zone: TimeZone(secondsFromGMT: 0)!)
    }

    /// Call on activation. This also retries pending offline reports.
    public func active() async throws {
        guard enabled else { return }
        let day = utc(clock())
        if state.activeDay == nil || day > state.activeDay! {
            var next = state
            next.queue.append(Report(event: "$active", day: day, id: UUID(), first: state.activeDay == nil))
            next.activeDay = day
            try save(next)
        }
        try await flush()
    }

    public func usageDay(_ key: String, goal: Int) async throws {
        try await record(key, kind: "days", goal: goal)
    }

    public func increment(_ key: String, goal: Int) async throws {
        try await record(key, kind: "increment", goal: goal)
    }

    public func reach(_ key: String, step: Int, goal: Int) async throws {
        try await record(key, kind: "level", goal: goal, step: step)
    }

    public func count(_ key: String) async throws {
        try await record(key, kind: "count", goal: 0)
    }

    private func record(_ key: String, kind: String, goal: Int, step: Int? = nil) async throws {
        guard enabled else { return }
        guard key.range(of: "^[a-z][a-z0-9_]{0,47}$", options: .regularExpression) != nil,
              kind == "count" || (2...1000).contains(goal),
              step == nil || (1...goal).contains(step!) else { throw Failure.invalidEvent }
        let now = clock()
        var next = state
        var report = Report(event: key, day: utc(now), id: UUID())
        if kind != "count" {
            var position = next.positions[key] ?? Position(kind: kind)
            guard position.kind == kind else { throw Failure.invalidEvent }
            let value = step ?? position.step + 1
            guard value > position.step, value <= goal else { return try await flush() }
            if kind == "days" {
                let localDay = date(now, zone: .current)
                guard position.dates.insert(localDay).inserted else { return try await flush() }
            }
            report.value = value
            report.previous = position.ticket
            position.step = value
            position.ticket = report.id
            next.positions[key] = position
        }
        guard next.queue.count < 1000 else { throw Failure.queueFull }
        next.queue.append(report)
        try save(next)
        try await flush()
    }

    /// One sender per client, preserving order and UUIDs even after transport failures.
    public func flush() async throws {
        guard enabled else { return }
        if let sending { return try await sending.value }
        let generation = epoch
        let work = Task { try await self.drain(generation) }
        sending = work
        try await work.value
    }

    private func drain(_ generation: Int) async throws {
        defer { if epoch == generation { sending = nil } }
        while enabled, generation == epoch, let head = state.queue.first {
            try Task.checkCancellation()
            let expired = head.day < utc(clock().addingTimeInterval(-30 * 86400))
            var dropChain = expired
            if !expired {
                do { try await transport(head) }
                catch Failure.rejected(let code) where [400, 404, 409, 410].contains(code) {
                    dropChain = true
                }
            }
            guard enabled, generation == epoch else { return }
            var next = state
            next.queue.removeFirst()
            if dropChain {
                // A rejected or expired predecessor would invalidate all later receipts.
                if head.value != nil {
                    next.positions[head.event] = nil
                    next.queue.removeAll { $0.event == head.event }
                }
                try save(next)
                if !expired { throw Failure.invalidEvent }
            } else {
                try save(next)
            }
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
