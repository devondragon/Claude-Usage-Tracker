import XCTest
@testable import Claude_Usage

@MainActor
final class MultiProfileBarValuesTests: XCTestCase {

    private let now = ISO8601DateFormatter().date(from: "2026-11-02T17:27:00Z")!

    func testNormalProfile() {
        // Session values compare reset times against the real clock
        // (`effectiveSessionPercentage`, `elapsedFraction`), so build them
        // from Date() instead of the fixed `now`.
        let current = Date()
        var usage = ClaudeUsage.empty
        usage.sessionPercentage = 42
        usage.sessionResetTime = current.addingTimeInterval(2 * 3600)
        usage.weeklyPercentage = 31
        usage.weeklyResetTime = current.addingTimeInterval(3 * 86_400)

        let values = MultiProfileBarValues.make(for: usage, showWeek: true, now: current)

        XCTAssertEqual(values.primaryUsed, 42)
        XCTAssertEqual(values.secondaryUsed, 31)
        XCTAssertNotNil(values.primaryElapsed)
        XCTAssertNotNil(values.secondaryElapsed)
        XCTAssertFalse(values.isSpend)
    }

    func testSpendProfile() {
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.hasWeeklyWindow = false
        usage.costUsed = 2985
        usage.costLimit = 150000
        usage.costCurrency = "USD"

        let values = MultiProfileBarValues.make(for: usage, showWeek: true, now: now)

        XCTAssertEqual(values.primaryUsed, 1.99, accuracy: 0.001)
        XCTAssertEqual(values.primaryElapsed ?? 0, 0.058, accuracy: 0.001)
        XCTAssertNil(values.secondaryUsed)
        XCTAssertNil(values.secondaryElapsed)
        XCTAssertTrue(values.isSpend)
    }

    func testIdleSessionKeepsBothBars() {
        // five_hour null also means "no session running"; both bars stay.
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.weeklyPercentage = 31
        usage.weeklyResetTime = now.addingTimeInterval(3 * 86_400)

        let values = MultiProfileBarValues.make(for: usage, showWeek: true, now: now)

        XCTAssertEqual(values.primaryUsed, 0)
        XCTAssertEqual(values.secondaryUsed, 31)
        XCTAssertFalse(values.isSpend)
    }

    func testSpendLabelSurvivesThreeCharacterLimit() {
        // The renderer shows at most three characters of a profile label.
        XCTAssertEqual(MultiProfileBarValues.label(for: "Tribe", isSpend: true), "Tr$")
        XCTAssertEqual(MultiProfileBarValues.label(for: "T", isSpend: true), "T$")
        XCTAssertEqual(MultiProfileBarValues.label(for: "Personal", isSpend: false), "Personal")
    }

    func testSpendOverCapDrawsFull() {
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.hasWeeklyWindow = false
        usage.costUsed = 160000
        usage.costLimit = 150000

        XCTAssertEqual(MultiProfileBarValues.make(for: usage, showWeek: true, now: now).primaryUsed, 100)
    }

    func testNoSessionPlanDrawsOnlyWeeklyBar() {
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.planHasNoSessionLimit = true
        usage.weeklyPercentage = 18
        usage.weeklyResetTime = now.addingTimeInterval(2 * 86_400)

        for showWeek in [true, false] {
            let values = MultiProfileBarValues.make(for: usage, showWeek: showWeek, now: now)
            XCTAssertEqual(values.primaryUsed, 18)
            XCTAssertNotNil(values.primaryElapsed)
            XCTAssertNil(values.secondaryUsed)
            XCTAssertNil(values.secondaryElapsed)
            XCTAssertFalse(values.isSpend)
        }
    }

    func testSpendLimitWinsOverNoSessionPlan() {
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.hasWeeklyWindow = false
        usage.planHasNoSessionLimit = true
        usage.costUsed = 2985
        usage.costLimit = 150000

        XCTAssertTrue(MultiProfileBarValues.make(for: usage, showWeek: true, now: now).isSpend)
    }

    // MARK: - Show Session / Show Week (upstream #373)

    private func sessionLimitedUsage() -> ClaudeUsage {
        let current = Date()
        var usage = ClaudeUsage.empty
        usage.sessionPercentage = 42
        usage.sessionResetTime = current.addingTimeInterval(2 * 3600)
        usage.weeklyPercentage = 31
        usage.weeklyResetTime = current.addingTimeInterval(3 * 86_400)
        return usage
    }

    func testSessionHiddenDrawsOnlyWeeklyBar() {
        let values = MultiProfileBarValues.make(
            for: sessionLimitedUsage(), showSession: false, showWeek: true, now: Date()
        )

        XCTAssertEqual(values.primaryUsed, 31)
        XCTAssertNotNil(values.primaryElapsed)
        XCTAssertNil(values.secondaryUsed)
        XCTAssertNil(values.secondaryElapsed)
        XCTAssertFalse(values.isSpend)
    }

    func testWeekHiddenDrawsOnlySessionBar() {
        let values = MultiProfileBarValues.make(
            for: sessionLimitedUsage(), showSession: true, showWeek: false, now: Date()
        )

        XCTAssertEqual(values.primaryUsed, 42)
        XCTAssertNil(values.secondaryUsed)
        XCTAssertNil(values.secondaryElapsed)
    }

    func testBothHiddenFallsBackToSessionBar() {
        // The settings UI prevents this; a profile must still draw something.
        let values = MultiProfileBarValues.make(
            for: sessionLimitedUsage(), showSession: false, showWeek: false, now: Date()
        )

        XCTAssertEqual(values.primaryUsed, 42)
        XCTAssertNil(values.secondaryUsed)
    }

    func testSessionHiddenWithoutWeeklyLimitKeepsSessionBar() {
        var usage = sessionLimitedUsage()
        usage.hasWeeklyWindow = false

        let values = MultiProfileBarValues.make(
            for: usage, showSession: false, showWeek: true, now: Date()
        )

        XCTAssertEqual(values.primaryUsed, 42)
        XCTAssertNil(values.secondaryUsed)
    }

    func testNoSessionPlanIgnoresBothToggles() {
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.planHasNoSessionLimit = true
        usage.weeklyPercentage = 18
        usage.weeklyResetTime = now.addingTimeInterval(2 * 86_400)

        for showSession in [true, false] {
            for showWeek in [true, false] {
                let values = MultiProfileBarValues.make(
                    for: usage, showSession: showSession, showWeek: showWeek, now: now
                )
                XCTAssertEqual(values.primaryUsed, 18)
                XCTAssertNil(values.secondaryUsed)
                XCTAssertFalse(values.isSpend)
            }
        }
    }

    func testSpendProfileIgnoresSessionToggle() {
        var usage = ClaudeUsage.empty
        usage.hasSessionWindow = false
        usage.hasWeeklyWindow = false
        usage.costUsed = 2985
        usage.costLimit = 150000

        let values = MultiProfileBarValues.make(for: usage, showSession: false, showWeek: true, now: now)
        XCTAssertTrue(values.isSpend)
        XCTAssertNil(values.secondaryUsed)
    }

    // MARK: - Config decoding

    func testConfigDecodesOldDataWithoutShowSession() throws {
        let json = #"{"iconStyle":"percentage","showWeek":false,"showProfileLabel":true}"#
        let config = try JSONDecoder().decode(MultiProfileDisplayConfig.self, from: Data(json.utf8))

        XCTAssertTrue(config.showSession)
        XCTAssertFalse(config.showWeek)
        XCTAssertEqual(config.iconStyle, .percentage)
    }

    func testConfigNeverDecodesBothHidden() throws {
        let json = #"{"iconStyle":"concentric","showSession":false,"showWeek":false,"showProfileLabel":true}"#
        let config = try JSONDecoder().decode(MultiProfileDisplayConfig.self, from: Data(json.utf8))

        XCTAssertTrue(config.showSession)
        XCTAssertFalse(config.showWeek)
    }

    func testConfigRoundTripsShowSession() throws {
        var config = MultiProfileDisplayConfig.default
        XCTAssertTrue(config.showSession)
        config.showSession = false
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MultiProfileDisplayConfig.self, from: data)

        XCTAssertFalse(decoded.showSession)
        XCTAssertTrue(decoded.showWeek)
    }
}
