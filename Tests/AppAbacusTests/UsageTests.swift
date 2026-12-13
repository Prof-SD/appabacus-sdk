import XCTest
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
