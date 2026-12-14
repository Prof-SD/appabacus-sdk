import XCTest
import StoreKit
#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(MarketplaceKit)
import MarketplaceKit
#endif
@testable import AppAbacus

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 12))!
    func now() -> Date { lock.withLock { time } }
    func add(_ days: Int) { lock.withLock { time = Calendar.current.date(byAdding: .day, value: days, to: time)! } }
}

private actor Collector {
    var reports = [AppAbacus.Report]()
    var offline = false
    func setOffline(_ value: Bool) { offline = value }
    func send(_ report: AppAbacus.Report) throws {
        reports.append(report)
        if offline { throw URLError(.notConnectedToInternet) }
    }
}

final class UsageTests: XCTestCase {
    private let clock = TestClock()
    private let collector = Collector()
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func make() throws -> AppAbacus {
        try AppAbacus(file:file,clock:{ [clock] in clock.now() },transport:{ [collector] in try await collector.send($0) })
    }

    func testDevelopmentAndUnidentifiedInstallsStayInSandbox() async {
        let environment = await AppAbacus.Environment.current()
        XCTAssertEqual(environment, .sandbox)
    }

    #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(MarketplaceKit)
    @available(iOS 17.4, *)
    func testDistributionChannelTakesPriorityOverBuildConfiguration() {
        XCTAssertEqual(AppAbacus.Environment.marketplace(.appStore), .live)
        XCTAssertEqual(AppAbacus.Environment.marketplace(.testFlight), .sandbox)
        XCTAssertEqual(AppAbacus.Environment.marketplace(.other), .sandbox)
        XCTAssertEqual(AppAbacus.Environment.marketplace(.marketplace("example")), .sandbox)
    }
    #endif

    @available(iOS 16, macOS 13, tvOS 16, watchOS 9, *)
    func testOnlyProductionStoreKitTransactionsSelectLive() {
        XCTAssertEqual(AppAbacus.Environment.storeKit(.production), .live)
        XCTAssertEqual(AppAbacus.Environment.storeKit(.sandbox), .sandbox)
        XCTAssertEqual(AppAbacus.Environment.storeKit(.xcode), .sandbox)
        XCTAssertEqual(AppAbacus.Environment.storeKit(.init(rawValue: "Unknown")), .sandbox)
    }

    func testAutomaticSetupRejectsMissingSwappedAndTemporaryKeys() {
        let endpoint = URL(string: "https://example.com/v1/report")!
        for (id, sandbox, live) in [
            (" ", "tk_test_example", "tk_live_example"),
            ("app", "", "tk_live_example"),
            ("app", "tk_test_example", ""),
            ("app", "tk_live_example", "tk_test_example"),
            ("app", "tk_agent_example", "tk_live_example"),
            ("app", "tk_test_example", "tk_test_example"),
        ] {
            XCTAssertThrowsError(try AppAbacus(endpoint: endpoint, appID: id, sandboxWriteKey: sandbox,
                                               liveWriteKey: live, release: nil, environment: .sandbox)) {
                XCTAssertEqual($0 as? AppAbacus.Failure, .invalidConfiguration)
            }
        }
    }

    func testAutomaticWithdrawalClearsBothQueues() async throws {
        let other = file.appendingPathExtension("other")
        defer { try? FileManager.default.removeItem(at: other) }
        try Data("pending".utf8).write(to: other)
        let kit = try AppAbacus(file: file, clock: { Date() }, alternateFile: other,
                                transport: { [collector] in try await collector.send($0) })
        await kit.enable()
        try await kit.active()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        try await kit.disable()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }

    func testDistinctDaysOverWeeksIncludingRestartAndSameDay() async throws {
        var kit = try make()
        try await kit.usageDay("play",goal:7)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        await kit.enable()
        try await kit.usageDay("play",goal:7)
        try await kit.usageDay("play",goal:7)
        clock.add(9)
        try await kit.usageDay("play",goal:7)
        kit = try make()
        await kit.enable()
        try await kit.usageDay("play",goal:7)
        clock.add(10)
        try await kit.usageDay("play",goal:7)
        clock.add(-10)
        try await kit.usageDay("play",goal:7)
        clock.add(11)
        try await kit.usageDay("play",goal:7)
        let reports = await collector.reports
        XCTAssertEqual(reports.compactMap(\.value), [1,2,3,4])
        XCTAssertNil(reports[0].previous)
        XCTAssertEqual(reports[3].previous,reports[2].id)
        XCTAssertNotEqual(reports[3].id,reports[2].id)
        for _ in 0..<6 { clock.add(1); try await kit.usageDay("play",goal:7) }
        let final = await collector.reports
        XCTAssertEqual(final.count,7)
    }

    func testAnonymousActivityAndParticipation() async throws {
        var kit = try make()
        await kit.enable()
        try await kit.active()
        try await kit.active()
        try await kit.track("workout")
        kit = try make()
        await kit.enable()
        try await kit.track("workout")
        try await kit.count("other")
        clock.add(1)
        try await kit.active()
        try await kit.track("workout")
        clock.add(6)
        try await kit.active()
        clock.add(23)
        try await kit.active()
        clock.add(32)
        try await kit.active()
        let reports = await collector.reports
        let activity = reports.filter { $0.event == "$active" }
        XCTAssertEqual(activity.compactMap(\.first), [true, false, false, false, false])
        XCTAssertEqual(activity.compactMap(\.gap), [30, 1, 6, 23, 30])
        XCTAssertEqual(activity.compactMap(\.retentionDay), [1, 7, 30])
        XCTAssertEqual(reports.compactMap(\.dailyFirst), [true, false, true, true])
        try await kit.disable()
        await kit.enable()
        try await kit.active()
        let fresh = await collector.reports.last
        XCTAssertEqual(fresh?.first, true)
    }

    func testLegacyStateDoesNotInventFirstUse() async throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let yesterday = formatter.string(from: clock.now().addingTimeInterval(-86400))
        let prior = #"{"activeDay":"\#(yesterday)","positions":{},"queue":[]}"#
        try Data(prior.utf8).write(to: file)
        let kit = try make()
        await kit.enable()
        try await kit.active()
        clock.add(1)
        try await kit.active()
        let reports = await collector.reports
        XCTAssertEqual(reports.compactMap(\.first), [false, false])
        XCTAssertEqual(reports.compactMap(\.gap), [30, 1])
        XCTAssertTrue(reports.compactMap(\.retentionDay).isEmpty)
    }

    func testGoalAndIndependentEvents() async throws {
        let kit = try make()
        await kit.enable()
        try await kit.active()
        try await kit.active()
        for n in [2,5,3,5,7] { try await kit.reach("floor",step:n,goal:7) }
        try await kit.count("action")
        try await kit.count("action")
        for _ in 0..<6 { try await kit.increment("puzzle",goal:2) }
        let reports = await collector.reports
        XCTAssertEqual(reports.map(\.event),["$active","floor","floor","floor","action","action","puzzle","puzzle"])
        XCTAssertEqual(reports.compactMap(\.value),[2,5,7,1,2])
        XCTAssertNil(reports[6].previous)
        try await kit.disable()
        try await kit.active()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testPropertiesPersistAsJSONAcrossRetries() async throws {
        let kit = try make()
        let day = 4
        let difficulty = "hard"
        await kit.enable()
        await collector.setOffline(true)
        do {
            try await kit.track("workout", properties: ["day": day, "difficulty": difficulty, "bonus": false])
            XCTFail()
        } catch is URLError {}
        let reloaded = try make()
        await collector.setOffline(false)
        await reloaded.enable()
        try await reloaded.flush()
        let reports = await collector.reports
        XCTAssertEqual(reports.count, 2)
        XCTAssertEqual(reports[0].id, reports[1].id)
        let encoded = try JSONEncoder().encode(reports[1])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let props = try XCTUnwrap(json["properties"] as? [String: Any])
        XCTAssertEqual(props["day"] as? Int, day)
        XCTAssertEqual(props["difficulty"] as? String, difficulty)
        XCTAssertEqual(props["bonus"] as? Bool, false)
        do {
            try await reloaded.count("workout", properties: [" ": true])
            XCTFail()
        } catch AppAbacus.Failure.invalidEvent {}
    }

    func testNestedPropertiesAndPayloadSize() async throws {
        let kit = try make()
        await kit.enable()
        let props = try AppAbacus.properties(json: #"{"result":{"passed":true},"choices":[4,"x",null]}"#)
        try await kit.usageDay("play", goal: 7, properties: props)
        let reports = await collector.reports
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reports[0])) as? [String: Any]
        let values = try XCTUnwrap(json?["properties"] as? [String: Any])
        XCTAssertEqual((values["result"] as? [String: Bool])?["passed"], true)
        XCTAssertEqual((values["choices"] as? [Any])?.count, 3)
        do {
            try await kit.count("play", properties: ["big": String(repeating: "X", count: 4096)])
            XCTFail()
        } catch AppAbacus.Failure.invalidEvent {}
    }

    func testRetriesUseSameTicketAcrossRestarts() async throws {
        let kit = try make()
        await kit.enable()
        await collector.setOffline(true)
        do { try await kit.increment("step",goal:7); XCTFail() } catch is URLError {}
        await collector.setOffline(false)
        let reloaded = try make()
        await reloaded.enable()
        try await reloaded.increment("step",goal:7)
        let reports = await collector.reports
        XCTAssertEqual(reports.count,3)
        XCTAssertEqual(reports[0].id,reports[1].id)
        XCTAssertEqual(reports[1].id,reports[2].previous)
    }
}
