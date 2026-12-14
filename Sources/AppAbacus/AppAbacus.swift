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
        var sdk: String? = "swift/0.7.0"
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
    private var sending: Task<Void, Error>?
    private var epoch = 0

    /// Resolve the installation once per launch. Only App Store installs use Live.
    public init(endpoint: URL, appID: String, sandboxWriteKey: String, liveWriteKey: String,
                release: String? = AppAbacus.bundleRelease) async throws {
        try self.init(endpoint: endpoint, appID: appID, sandboxWriteKey: sandboxWriteKey,
                      liveWriteKey: liveWriteKey, release: release, environment: await Environment.current())
    }

    init(endpoint: URL, appID: String, sandboxWriteKey: String, liveWriteKey: String,
         release: String?, environment: Environment) throws {
        // Catch reversed keys and temporary agent credentials before opening either queue.
        guard !appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              sandboxWriteKey.hasPrefix("tk_test_"), liveWriteKey.hasPrefix("tk_live_") else {
            throw Failure.invalidConfiguration
        }
        let live = environment == .live
        try self.init(endpoint: endpoint, writeKey: live ? liveWriteKey : sandboxWriteKey,
                      namespace: appID + "-" + environment.rawValue, release: release,
                      alternateNamespace: appID + (live ? "-sandbox" : "-live"))
    }

    /// Pin this client to a single environment, including for sandbox-only integrations.
    public init(endpoint: URL, writeKey: String, namespace: String? = nil,
                release: String? = AppAbacus.bundleRelease) throws {
        try self.init(endpoint: endpoint, writeKey: writeKey, namespace: namespace ?? writeKey,
                      release: release, alternateNamespace: nil)
    }

    private init(endpoint: URL, writeKey: String, namespace: String, release: String?,
                 alternateNamespace: String?) throws {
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
                      alternateFile: alternateNamespace.map(stateFile)) { report in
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
         transport: @escaping @Sendable (Report) async throws -> Void) throws {
        if let release, release.range(of: "^[a-zA-Z0-9][a-zA-Z0-9.+_() -]{0,47}$", options: .regularExpression) == nil {
            throw Failure.invalidConfiguration
        }
        self.release = release
        self.file = file
        self.alternateFile = alternateFile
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
        // Consent withdrawal also clears pending reports from a previous installation channel.
        for url in [file, alternateFile].compactMap({ $0 }) {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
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
            var report = Report(event: "$active", day: day, id: UUID(), first: state.activeDay == nil, release: release)
            // Upgrades can join rolling counts without inventing a first-use date.
            if let previous = state.activeDay, state.measuredActivity == true {
                report.gap = min(30, distance(previous, day))
            } else {
                report.gap = 30
            }
            if state.activeDay == nil { next.firstActivity = day; next.initialRelease = release }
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
        guard key.range(of: "^[a-z][a-z0-9_]{0,47}$", options: .regularExpression) != nil,
              kind == "count" || (2...1000).contains(goal),
              step == nil || (1...goal).contains(step!) else { throw Failure.invalidEvent }
        let now = clock()
        var next = state
        var report = Report(event: key, day: utc(now), id: UUID(), release: release, dailyFirst: false)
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
        if !properties.isEmpty {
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
