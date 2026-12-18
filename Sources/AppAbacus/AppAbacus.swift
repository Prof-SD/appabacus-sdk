import Foundation
import CryptoKit
#if canImport(StoreKit)
import StoreKit
#endif
#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(MarketplaceKit)
import MarketplaceKit
#endif
#if os(macOS)
import Security
#endif

// One client per app/environment. Only explicit calls can start reporting.
public actor AppAbacus {
    public enum Failure: Error, Equatable {
        case invalidConfiguration, invalidEvent, queueFull, rejected(Int)
    }

    /// Send JSON-compatible values directly, including Swift Int, Bool and String variables.
    public typealias Properties = [String: any Encodable & Sendable]

    /// Use when a property map is already available as JSON.
    public static func properties(json: String) throws -> Properties {
        try JSONDecoder().decode([String: PropertyValue].self, from: Data(json.utf8))
    }

    // Keep queued values strongly typed through persistence and retries.
    enum PropertyValue: Codable, Sendable {
        case null, boolean(Bool), number(Double), text(String)
        case array([PropertyValue]), object([String: PropertyValue])

        init(from decoder: Decoder) throws {
            guard decoder.codingPath.count <= 48 else { throw Failure.invalidEvent }
            let item = try decoder.singleValueContainer()
            if item.decodeNil() { self = .null }
            else if let value = try? item.decode(Bool.self) { self = .boolean(value) }
            else if let value = try? item.decode(String.self) { self = .text(value) }
            else if let value = try? item.decode(Double.self) { self = .number(value) }
            else if let value = try? item.decode([PropertyValue].self) { self = .array(value) }
            else { self = .object(try item.decode([String: PropertyValue].self)) }
        }

        var depth: Int {
            switch self {
            case .array(let values): return (values.map(\.depth).max() ?? -1) + 1
            case .object(let fields): return (fields.values.map(\.depth).max() ?? -1) + 1
            default: return 0
            }
        }

        func encode(to encoder: Encoder) throws {
            var item = encoder.singleValueContainer()
            switch self {
            case .null: try item.encodeNil()
            case .boolean(let v): try item.encode(v)
            case .text(let v): try item.encode(v)
            case .number(let v): try item.encode(v)
            case .array(let v): try item.encode(v)
            case .object(let v): try item.encode(v)
            }
        }
    }

    struct Report: Codable, Sendable {
        let event: String
        let day: String
        let id: UUID
        var sdk: String? = "swift/0.8.0"
        var previous: UUID?
        var value: Int?
        var first: Bool?
        var release: String?
        var initialRelease: String?
        var gap: Int?
        var retentionDay: Int?
        var dailyFirst: Bool?
        var properties: [String: PropertyValue]?
    }

    private struct Position: Codable {
        var step = 0
        var ticket: UUID?
        var dates = Set<String>()
        var kind: String
    }

    private struct State: Codable {
        var activeDay: String?
        var measuredActivity: Bool?
        var firstActivity: String?
        var initialRelease: String?
        var participated: [String: String]?
        var positions: [String: Position] = [:]
        var queue: [Report] = []
    }

    private let file: URL
    private let alternateFile: URL?
    private let transport: @Sendable (Report) async throws -> Void
    private let clock: @Sendable () -> Date
    private var state: State
    private let release: String?
    private var enabled = false
    private var usage: UsageControl?
    private var usageObservers: [UUID: AsyncStream<UsageStatus>.Continuation] = [:]
    private var sending: Task<Void, Error>?
    private var epoch = 0

    /// Resolve the installation once per launch. Only App Store installs use Live.
    public init(endpoint: URL, appID: String, sandboxWriteKey: String, liveWriteKey: String,
                release: String? = AppAbacus.bundleRelease, usagePolicy: UsagePolicy? = nil,
                previousChoice: Bool? = nil) async throws {
        try self.init(endpoint: endpoint, appID: appID, sandboxWriteKey: sandboxWriteKey,
                      liveWriteKey: liveWriteKey, release: release, environment: await Environment.current(),
                      usagePolicy: usagePolicy, previousChoice: previousChoice)
    }

    init(endpoint: URL, appID: String, sandboxWriteKey: String, liveWriteKey: String,
         release: String?, environment: Environment, usagePolicy: UsagePolicy? = nil,
         previousChoice: Bool? = nil) throws {
        // Catch reversed keys and temporary agent credentials before opening either queue.
        guard !appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sandboxWriteKey.hasPrefix("tk_test_"), liveWriteKey.hasPrefix("tk_live_") else {
            throw Failure.invalidConfiguration
        }
        let live = environment == .live
        try self.init(endpoint: endpoint, writeKey: live ? liveWriteKey : sandboxWriteKey,
                      namespace: appID + "-" + environment.rawValue, release: release,
                      alternateNamespace: appID + (live ? "-sandbox" : "-live"),
                      preferenceNamespace: appID, usagePolicy: usagePolicy, previousChoice: previousChoice)
    }

    /// Pin this client to a single environment, including for sandbox-only integrations.
    public init(endpoint: URL, writeKey: String, namespace: String? = nil,
                release: String? = AppAbacus.bundleRelease, usagePolicy: UsagePolicy? = nil,
                previousChoice: Bool? = nil) throws {
        // Managed choices must survive write-key rotation. The dashboard uses <appID>-<environment>.
        if usagePolicy != nil && (namespace ?? "").isEmpty { throw Failure.invalidConfiguration }
        let name = namespace ?? writeKey
        let suffix = ["-sandbox", "-live"].first { name.hasSuffix($0) }
        let base = suffix.map { String(name.dropLast($0.count)) } ?? name
        let alternate = suffix.map { base + ($0 == "-live" ? "-sandbox" : "-live") }
        try self.init(endpoint: endpoint, writeKey: writeKey, namespace: name,
                      release: release, alternateNamespace: usagePolicy == nil ? nil : alternate, preferenceNamespace: base,
                      usagePolicy: usagePolicy, previousChoice: previousChoice)
    }

    private init(endpoint: URL, writeKey: String, namespace: String, release: String?,
                 alternateNamespace: String?, preferenceNamespace: String, usagePolicy: UsagePolicy?,
                 previousChoice: Bool?) throws {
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
        func stateFile(_ namespace: String) -> URL {
            let name = SHA256.hash(data: Data(namespace.utf8)).map { String(format: "%02x", $0) }.joined()
            return folder.appendingPathComponent(name + ".json")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let client = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        try self.init(file: stateFile(namespace), clock: { Date() }, release: release,
                      alternateFile: alternateNamespace.map(stateFile), usagePolicy: usagePolicy,
                      preferenceFile: stateFile(preferenceNamespace).appendingPathExtension("usage"),
                      previousChoice: previousChoice) { report in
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

    public static var bundleRelease: String? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let text = version + (build.map { " (" + $0 + ")" } ?? "")
        return text.range(of: "^[a-zA-Z0-9][a-zA-Z0-9.+_() -]{0,47}$", options: .regularExpression) != nil ? text : nil
    }

    init(file: URL, clock: @escaping @Sendable () -> Date, release: String? = nil, alternateFile: URL? = nil,
         usagePolicy: UsagePolicy? = nil, preferenceFile: URL? = nil, previousChoice: Bool? = nil,
         transport: @escaping @Sendable (Report) async throws -> Void) throws {
        if let release, release.range(of: "^[a-zA-Z0-9][a-zA-Z0-9.+_() -]{0,47}$", options: .regularExpression) == nil {
            throw Failure.invalidConfiguration
        }
        self.release = release
        self.file = file
        self.transport = transport
        self.clock = clock
        let preferences = preferenceFile ?? file.appendingPathExtension("usage")
        let managed = FileManager.default.fileExists(atPath: preferences.path)
        // Never reopen a managed namespace as an unrestricted legacy client.
        guard !managed || usagePolicy != nil, previousChoice == nil || usagePolicy != nil else {
            throw Failure.invalidConfiguration
        }
        self.alternateFile = alternateFile
        if let policy = usagePolicy {
            var control = try UsageControl(file: preferences, policy: policy, previousChoice: previousChoice)
            let saved = control.preferences
            if control.reconcile(policy) || !managed {
                // Old manual queues can contain properties or progress outside the new scope.
                try Self.removeReports(file, alternateFile)
            }
            if !managed || saved != control.preferences { try control.save() }
            self.usage = control
            self.enabled = control.status.isEnabled
        }
        let shouldLoad = enabled || usagePolicy == nil
        if shouldLoad && FileManager.default.fileExists(atPath: file.path) {
            self.state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } else {
            self.state = State()
        }
    }

    /// Legacy clients only. A policy-managed installation requires an explicit user choice.
    public func enable() {
        if usage == nil { enabled = true }
    }

    public var usageStatus: UsageStatus? { usage?.status }

    public func usageUpdates() -> AsyncStream<UsageStatus> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard let status = usage?.status else { continuation.finish(); return }
            usageObservers[id] = continuation
            continuation.yield(status)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(id) }
            }
        }
    }

    private func removeObserver(_ id: UUID) { usageObservers[id] = nil }

    /// Re-evaluate before reporting if the host's policy changes during the session.
    public func updateUsagePolicy(_ policy: UsagePolicy) throws {
        guard var next = usage else { throw Failure.invalidConfiguration }
        let clear = next.reconcile(policy)
        try apply(next, clear: clear)
    }

    /// Call only in response to a user decision. Automatic reporting never creates an opt-in.
    public func setUsageEnabled(_ value: Bool) throws {
        guard var next = usage, !value || next.policy.rule != .disabled else { throw Failure.invalidConfiguration }
        next.preferences.choice = value
        if !value { next.preferences.details = false }
        try apply(next, clear: !value)
    }

    public func setDetailedReportsEnabled(_ value: Bool) throws {
        guard var next = usage, next.status.isEnabled, next.policy.offersDetails else {
            throw Failure.invalidConfiguration
        }
        guard next.preferences.details != value else { return }
        next.preferences.details = value
        try apply(next, clear: !value)
    }

    /// Acknowledging the automatic notice is not affirmative permission.
    public func dismissUsageNotice() throws {
        guard var next = usage, next.status.mode == .automatic else { return }
        next.preferences.noticeSeen = true
        try apply(next, clear: false)
    }

    private func apply(_ next: UsageControl, clear: Bool) throws {
        // Withdrawing detail access must not count a second active installation today.
        var basic: State?
        if clear, next.status.isEnabled, let current = usage, current.status.includesDetails,
           current.policy.version == next.policy.version, current.policy.countEvents == next.policy.countEvents {
            basic = State(activeDay: state.activeDay, measuredActivity: state.measuredActivity,
                          firstActivity: state.firstActivity,
                          participated: state.participated?.filter { next.policy.countEvents.contains($0.key) })
        }
        if clear { stop() }
        do {
            // Persist a denial before cleanup. A restart must never replay a withdrawn queue.
            if next.status.isEnabled && clear {
                try Self.removeReports(file, alternateFile)
                if let basic { try save(basic) }
            }
            try next.save()
            usage = next
            if !next.status.isEnabled { try Self.removeReports(file, alternateFile) }
            enabled = next.status.isEnabled
        } catch {
            if clear {
                var stopped = next
                stopped.preferences.choice = false
                stopped.preferences.details = false
                usage = stopped
                try? stopped.save()
                try? Self.removeReports(file, alternateFile)
                for observer in usageObservers.values { observer.yield(stopped.status) }
            }
            throw error
        }
        for observer in usageObservers.values { observer.yield(next.status) }
    }

    /// Stop sending. Pending event chains cannot safely resume from an unsent receipt.
    public func disable() throws {
        if usage != nil { try setUsageEnabled(false); return }
        stop()
        try Self.removeReports(file, alternateFile)
    }

    private func stop() {
        enabled = false
        epoch += 1
        sending?.cancel()
        sending = nil
        state = State()
    }

    private static func removeReports(_ file: URL, _ alternateFile: URL?) throws {
        var failure: Error?
        for url in [file, alternateFile].compactMap({ $0 }) {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { continue }
            catch { failure = error }
        }
        if let failure { throw failure }
    }

    private var detailed: Bool { usage?.status.includesDetails ?? true }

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

    private func distance(_ start: String, _ end: String) -> Int {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        guard let a = formatter.date(from: start), let b = formatter.date(from: end) else { return 31 }
        return Int(b.timeIntervalSince(a) / 86400)
    }

    /// Call on activation. This also retries pending offline reports.
    public func active() async throws {
        guard enabled else { return }
        let day = utc(clock())
        if state.activeDay == nil || day > state.activeDay! {
            var next = state
            let version = detailed ? release : nil
            var report = Report(event: "$active", day: day, id: UUID(), first: state.activeDay == nil, release: version)
            // Upgrades can join rolling counts without inventing a first-use date.
            if let previous = state.activeDay, state.measuredActivity == true {
                report.gap = min(30, distance(previous, day))
            } else {
                report.gap = 30
            }
            if state.activeDay == nil { next.firstActivity = day; next.initialRelease = version }
            if let start = next.firstActivity {
                let age = distance(start, day)
                if [1, 7, 30].contains(age) { report.retentionDay = age; report.initialRelease = next.initialRelease }
                if age >= 30 { next.firstActivity = nil; next.initialRelease = nil }
            }
            next.measuredActivity = true
            next.queue.append(report)
            next.activeDay = day
            try save(next)
        }
        try await flush()
    }

    public func usageDay(_ key: String, goal: Int, properties: Properties = [:]) async throws {
        try await record(key, kind: "days", goal: goal, properties: properties)
    }

    public func increment(_ key: String, goal: Int, properties: Properties = [:]) async throws {
        try await record(key, kind: "increment", goal: goal, properties: properties)
    }

    public func reach(_ key: String, step: Int, goal: Int, properties: Properties = [:]) async throws {
        try await record(key, kind: "level", goal: goal, step: step, properties: properties)
    }

    public func count(_ key: String, properties: Properties = [:]) async throws {
        try await record(key, kind: "count", goal: 0, properties: properties)
    }

    /// A convenience name for count. Use this on Event count measurements.
    public func track(_ key: String, properties: Properties = [:]) async throws {
        try await count(key, properties: properties)
    }

    private func record(_ key: String, kind: String, goal: Int, step: Int? = nil,
                        properties: Properties) async throws {
        guard enabled else { return }
        if !detailed {
            guard kind == "count", usage?.policy.countEvents.contains(key) == true else { return }
        }
        guard key.range(of: "^[a-z][a-z0-9_]{0,47}$", options: .regularExpression) != nil,
              kind == "count" || (2...1000).contains(goal),
              step == nil || (1...goal).contains(step!) else { throw Failure.invalidEvent }
        let now = clock()
        var next = state
        var report = Report(event: key, day: utc(now), id: UUID(), release: detailed ? release : nil, dailyFirst: false)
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
        if detailed && !properties.isEmpty {
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            guard properties.keys.allSatisfy({
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !$0.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            }) else { throw Failure.invalidEvent }
            report.properties = try properties.mapValues { value in
                let field = try decoder.decode(PropertyValue.self, from: encoder.encode(value))
                guard field.depth <= 32 else { throw Failure.invalidEvent }
                return field
            }
            guard try String(decoding: encoder.encode(report), as: UTF8.self).utf16.count <= 4096 else {
                throw Failure.invalidEvent
            }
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
            var outgoing = head
            if !expired {
                // Only successful earlier deliveries can consume this UTC day's first report.
                if head.dailyFirst != nil { outgoing.dailyFirst = (state.participated?[head.event] ?? "") < head.day }
                do { try await transport(outgoing) }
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
                if outgoing.dailyFirst == true {
                    if next.participated == nil { next.participated = [:] }
                    next.participated?[head.event] = head.day
                }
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

extension AppAbacus {
    enum Environment: String {
        case sandbox, live

        static func current() async -> Self {
            #if DEBUG || targetEnvironment(simulator)
            return .sandbox
            #else
            let bundle = Bundle.main
            guard let bundleID = bundle.bundleIdentifier, bundle.bundleURL.pathExtension == "app",
                  bundle.url(forResource: "embedded", withExtension: "mobileprovision") == nil else {
                return .sandbox
            }
            #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(MarketplaceKit)
            if #available(iOS 17.4, *), !ProcessInfo.processInfo.isiOSAppOnMac,
               let distributor = try? await AppDistributor.current {
                return marketplace(distributor)
            }
            #endif
            #if canImport(StoreKit)
            if #available(iOS 16, macOS 13, tvOS 16, watchOS 9, *) {
                guard case .verified(let app) = try? await AppTransaction.shared,
                      app.bundleID == bundleID else { return .sandbox }
                return storeKit(app.environment)
            }
            #endif
            // Only older systems lack AppTransaction. Never infer production from a missing receipt.
            guard let receipt = bundle.appStoreReceiptURL,
                  FileManager.default.fileExists(atPath: receipt.path) else { return .sandbox }
            #if os(macOS)
            return macAppStoreSignature() ? .live : .sandbox
            #elseif os(iOS) && !targetEnvironment(macCatalyst)
            return !ProcessInfo.processInfo.isiOSAppOnMac && receipt.lastPathComponent == "receipt" ? .live : .sandbox
            #else
            return .sandbox
            #endif
            #endif
        }

        #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(MarketplaceKit)
        @available(iOS 17.4, *)
        static func marketplace(_ distributor: AppDistributor) -> Self {
            if case .appStore = distributor { return .live }
            return .sandbox
        }
        #endif

        #if os(macOS)
        // Mac TestFlight and App Store receipts have the same filename.
        private static func macAppStoreSignature() -> Bool {
            var code: SecCode?
            var requirement: SecRequirement?
            let rule = #"anchor apple generic and certificate leaf[subject.CN] = "Apple Mac OS Application Signing""#
            guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  let requirement else { return false }
            return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
        #endif

        #if canImport(StoreKit)
        @available(iOS 16, macOS 13, tvOS 16, watchOS 9, *)
        static func storeKit(_ verified: AppStore.Environment) -> Self {
            verified == .production ? .live : .sandbox
        }
        #endif
    }
}

#if canImport(StoreKit)
extension AppAbacus {
    /// Call once after a verified new purchase. Does not finish a transaction or transmit its identifier.
    public func purchase(_ key: String, result: VerificationResult<StoreKit.Transaction>) async throws {
        guard enabled, detailed else { return }
        guard case .verified(let transaction) = result, transaction.revocationDate == nil else { return }
        try await count(key, properties: ["product": transaction.productID])
    }
}
#endif

#if canImport(SwiftUI)
import SwiftUI

@available(iOS 15.0, macOS 12.0, *)
private struct ActivityModifier: ViewModifier {
    @Environment(\.scenePhase) var phase
    let analytics: AppAbacus
    func body(content: Content) -> some View {
        content.task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                try? await analytics.active()
                do { try await Task.sleep(nanoseconds: 60_000_000_000) }
                catch { break }
            }
        }
    }
}

@available(iOS 15.0, macOS 12.0, *)
extension View {
    public func appAbacusActivity(_ analytics: AppAbacus) -> some View {
        modifier(ActivityModifier(analytics: analytics))
    }
}
#endif
