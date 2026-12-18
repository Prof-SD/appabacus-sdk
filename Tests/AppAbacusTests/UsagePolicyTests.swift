import Foundation
import XCTest
@testable import AppAbacus

private actor Receiver {
    var reports = [AppAbacus.Report]()
    var offline = false
    func send(_ report: AppAbacus.Report) throws {
        if offline { throw URLError(.notConnectedToInternet) }
        reports.append(report)
    }
    func setOffline(_ value: Bool) { offline = value }
}

final class UsagePolicyTests: XCTestCase {
    typealias Policy = AppAbacus.UsagePolicy
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let receiver = Receiver()
    private let automatic = Policy(apple: .optOutAllowed, localLaw: .optOutAllowed,
                                   countEvents: ["round"], offersDetails: true)
    private let optIn = Policy(apple: .optOutAllowed, localLaw: .optInRequired,
                              countEvents: ["round"], offersDetails: true)
    private var live: URL { root.appendingPathComponent("live") }
    private var sandbox: URL { root.appendingPathComponent("sandbox") }
    private var choice: URL { root.appendingPathComponent("choice") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func make(_ policy: Policy, test: Bool = false, prior: Bool? = nil) throws -> AppAbacus {
        try AppAbacus(file: test ? sandbox : live, clock: { Date() }, release: "1.0",
                      alternateFile: test ? live : sandbox, usagePolicy: policy,
                      preferenceFile: choice, previousChoice: prior) { [receiver] in try await receiver.send($0) }
    }

    func testRuleMatrix() {
        let rules: [Policy.Rule] = [.unknown, .optInRequired, .optOutAllowed, .disabled]
        for apple in rules {
            for local in rules {
                let policy = Policy(apple: apple, localLaw: local)
                if apple == .disabled || local == .disabled { XCTAssertEqual(policy.rule, .disabled) }
                else if apple == .optOutAllowed && local == .optOutAllowed { XCTAssertEqual(policy.rule, .optOutAllowed) }
                else { XCTAssertEqual(policy.rule, .optInRequired) }
            }
        }
    }

    func testUnknownWaitsForOptInAndNeverBackfills() async throws {
        let kit = try make(Policy())
        var changes = await kit.usageUpdates().makeAsyncIterator()
        let initial = await changes.next()
        XCTAssertEqual(initial?.mode, .awaitingChoice)
        await kit.enable() // A leftover legacy call must not bypass policy.
        try await kit.active()
        try await kit.track("round")
        try await kit.usageDay("practice", goal: 7)
        try await kit.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        let before = await receiver.reports
        XCTAssertTrue(before.isEmpty)
        try await kit.setUsageEnabled(true)
        let updated = await changes.next()
        XCTAssertEqual(updated?.mode, .optedIn)
        let reopened = try make(Policy())
        try await reopened.active()
        let events = await receiver.reports
        XCTAssertEqual(events.map(\.event), ["$active"])
        XCTAssertEqual(events.first?.first, true)
    }

    func testAutomaticIsLimitedAndDismissalDoesNotGrantConsent() async throws {
        let kit = try make(automatic)
        let status = await kit.usageStatus
        XCTAssertEqual(status?.mode, .automatic)
        XCTAssertEqual(status?.showNotice, true)
        try await kit.active()
        try await kit.active()
        try await kit.count("round", properties: ["name": "never upload"])
        try await kit.track("another")
        try await kit.usageDay("round", goal: 7)
        try await kit.increment("round", goal: 7)
        try await kit.reach("round", step: 1, goal: 2)
        let reports = await receiver.reports
        XCTAssertEqual(reports.map(\.event), ["$active", "round"])
        XCTAssertTrue(reports.allSatisfy { $0.properties == nil && $0.release == nil && $0.previous == nil })
        try await kit.dismissUsageNotice()
        let reopened = try make(automatic)
        let dismissed = await reopened.usageStatus
        XCTAssertEqual(dismissed?.showNotice, false)
        try await reopened.updateUsagePolicy(optIn)
        let pending = await reopened.usageStatus
        XCTAssertEqual(pending?.mode, .awaitingChoice)
        XCTAssertEqual(pending?.showNotice, true)
        try await reopened.count("round")
        let after = await receiver.reports
        XCTAssertEqual(after.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
    }

    func testDeclineSurvivesSwitchToAutomaticAndHostMigration() async throws {
        let kit = try make(optIn)
        try await kit.setUsageEnabled(false)
        let next = try make(automatic, test: true, prior: true)
        let status = await next.usageStatus
        XCTAssertEqual(status?.mode, .optedOut)
        XCTAssertEqual(status?.showNotice, false)
        await next.enable()
        try await next.active()
        let none = await receiver.reports
        XCTAssertTrue(none.isEmpty)
        try await next.setUsageEnabled(true)
        try await next.active()
        let after = await receiver.reports
        XCTAssertEqual(after.count, 1)
    }

    func testExistingRefusalAndHardBlock() async throws {
        let kit = try make(automatic, prior: false)
        let initial = await kit.usageStatus
        XCTAssertEqual(initial?.mode, .optedOut)
        try await kit.updateUsagePolicy(Policy(apple: .disabled, localLaw: .optOutAllowed))
        do { try await kit.setUsageEnabled(true); XCTFail("Disabled policy overridden") }
        catch AppAbacus.Failure.invalidConfiguration {}
        try await kit.active()
        let after = await receiver.reports
        XCTAssertTrue(after.isEmpty)
        try await kit.updateUsagePolicy(automatic)
        let restored = await kit.usageStatus
        XCTAssertEqual(restored?.mode, .optedOut)
    }

    func testDetailsAreSeparateAndCannotReplayAfterWithdrawal() async throws {
        let kit = try make(automatic)
        try await kit.setDetailedReportsEnabled(true)
        try await kit.usageDay("practice", goal: 7, properties: ["level": 1])
        let detailed = await receiver.reports
        XCTAssertEqual(detailed.first?.release, "1.0")
        XCTAssertNotNil(detailed.first?.properties)
        await receiver.setOffline(true)
        do { try await kit.track("secret"); XCTFail("Should be offline") } catch is URLError {}
        try await kit.setDetailedReportsEnabled(false)
        await receiver.setOffline(false)
        let reopened = try make(automatic)
        try await reopened.flush()
        try await reopened.track("secret")
        try await reopened.track("round")
        let after = await receiver.reports
        XCTAssertEqual(after.map(\.event), ["practice", "round"])
        XCTAssertNil(after.last?.release)
    }

    func testWithdrawalClearsBothEnvironmentsAndStopsRetries() async throws {
        await receiver.setOffline(true)
        let first = try make(automatic, test: true)
        do { try await first.active(); XCTFail("Should be offline") } catch is URLError {}
        let second = try make(automatic)
        do { try await second.active(); XCTFail("Should be offline") } catch is URLError {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.path))
        try await second.disable()
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path))
        await receiver.setOffline(false)
        let reopened = try make(automatic, test: true)
        try await reopened.flush()
        try await reopened.active()
        let none = await receiver.reports
        XCTAssertTrue(none.isEmpty)
    }

    func testMigrationAndChangedScopeNeverReuseUnapprovedReports() async throws {
        try Data("legacy queue".utf8).write(to: live)
        let first = try make(optIn, prior: true)
        try await first.active()
        let optedIn = await first.usageStatus
        XCTAssertEqual(optedIn?.mode, .optedIn)
        let updated = try make(Policy(version: "2"))
        let status = await updated.usageStatus
        XCTAssertEqual(status?.mode, .awaitingChoice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        try Data("unreadable".utf8).write(to: choice)
        XCTAssertThrowsError(try make(automatic))
    }

    func testRevokingDetailsPreservesDailyCountAndDropsRelease() async throws {
        let kit = try make(automatic)
        try await kit.setDetailedReportsEnabled(true)
        try await kit.active()
        try await kit.count("round")
        try await kit.setDetailedReportsEnabled(false)
        let reopened = try make(automatic)
        try await reopened.active()
        try await reopened.count("round")
        let reports = await receiver.reports
        XCTAssertEqual(reports.map(\.event), ["$active", "round", "round"])
        XCTAssertEqual(reports.last?.dailyFirst, false)
        XCTAssertNil(reports.last?.release)
        let saved = try String(contentsOf: live, encoding: .utf8)
        XCTAssertFalse(saved.contains("initialRelease"))
    }

    func testPolicyTighteningCancelsAutomaticAndDetailedAccess() async throws {
        let kit = try make(automatic)
        try await kit.setDetailedReportsEnabled(true)
        try await kit.updateUsagePolicy(optIn)
        try await kit.setUsageEnabled(true)
        let status = await kit.usageStatus
        XCTAssertEqual(status?.mode, .optedIn)
        XCTAssertEqual(status?.includesDetails, false)
        try await kit.updateUsagePolicy(Policy(apple: .disabled))
        try await kit.active()
        let reports = await receiver.reports
        XCTAssertTrue(reports.isEmpty)
    }

    func testRevocationWhileSendingCannotRestoreQueue() async throws {
        let (stream, started) = AsyncStream<Void>.makeStream()
        let kit = try AppAbacus(file: live, clock: { Date() }, usagePolicy: automatic) { _ in
            started.yield()
            // Simulate a transport that completes successfully even after cancellation.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        let send = Task { try await kit.active() }
        var signals = stream.makeAsyncIterator()
        _ = await signals.next()
        try await kit.disable()
        try await send.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        let status = await kit.usageStatus
        XCTAssertEqual(status?.mode, .optedOut)
    }
}
