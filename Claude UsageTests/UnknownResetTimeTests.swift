import XCTest
@testable import Claude_Usage

/// A response without a readable reset time leaves a placeholder date in
/// `ClaudeUsage`. It must be flagged as unknown and never shown, used for pace,
/// or compared for reset detection (upstream #391).
@MainActor
final class UnknownResetTimeTests: XCTestCase {

    private func unknownUsage(session: Double = 42, weekly: Double = 31) -> ClaudeUsage {
        var usage = ClaudeUsage.noReading
        usage.sessionPercentage = session
        usage.weeklyPercentage = weekly
        return usage
    }

    // MARK: - Usage response

    private func parse(_ json: String) throws -> ClaudeUsage {
        try ClaudeAPIService.parseUsageResponse(Data(json.utf8))
    }

    func testMissingResetsAreMarkedUnknown() throws {
        let usage = try parse(#"""
        {
          "five_hour": { "utilization": 0, "resets_at": null },
          "seven_day": { "utilization": 12, "resets_at": "not a date" }
        }
        """#)
        XCTAssertFalse(usage.sessionResetKnown)
        XCTAssertFalse(usage.weeklyResetKnown)
        XCTAssertNil(usage.knownSessionResetTime)
        XCTAssertNil(usage.knownWeeklyResetTime)
        XCTAssertEqual(usage.weeklyPercentage, 12)
    }

    func testIdleSessionLeavesWeeklyResetKnown() throws {
        let usage = try parse(#"{"five_hour":null,"seven_day":{"utilization":1,"resets_at":"2026-12-23T09:00:00+00:00"}}"#)
        XCTAssertNil(usage.knownSessionResetTime)
        XCTAssertEqual(usage.knownWeeklyResetTime, usage.weeklyResetTime)
    }

    func testReportedResetsAreKnown() throws {
        let usage = try parse(#"{"five_hour":{"utilization":3,"resets_at":"2026-11-02T15:00:00+00:00"},"seven_day":{"utilization":1,"resets_at":"2026-11-03T17:00:00.123+00:00"}}"#)
        XCTAssertNotNil(usage.knownSessionResetTime)
        XCTAssertNotNil(usage.knownWeeklyResetTime)
    }

    // MARK: - Rate limit headers

    private func parseHeaders(_ headers: [String: String]) throws -> ClaudeUsage {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://example.invalid")!, statusCode: 200, httpVersion: nil, headerFields: headers
        ))
        return ClaudeAPIService.parseUsageFromRateLimitHeaders(response)
    }

    func testHeadersWithoutResetAreUnknown() throws {
        let usage = try parseHeaders(["anthropic-ratelimit-unified-5h-utilization": "0.4"])
        XCTAssertEqual(usage.sessionPercentage, 40, accuracy: 0.001)
        XCTAssertNil(usage.knownSessionResetTime)
        XCTAssertNil(usage.knownWeeklyResetTime)
    }

    func testHeadersWithResetAreKnown() throws {
        let usage = try parseHeaders([
            "anthropic-ratelimit-unified-5h-reset": "4000000000",
            "anthropic-ratelimit-unified-7d-reset": "4000500000"
        ])
        XCTAssertEqual(usage.knownSessionResetTime, Date(timeIntervalSince1970: 4_000_000_000))
        XCTAssertEqual(usage.knownWeeklyResetTime, Date(timeIntervalSince1970: 4_000_500_000))
    }

    // MARK: - Storage

    func testUsageSavedBeforeTheFlagsExistedCountsAsKnown() throws {
        let encoded = try JSONEncoder().encode(ClaudeUsage.noReading)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(legacy.removeValue(forKey: "sessionResetKnown"))
        XCTAssertNotNil(legacy.removeValue(forKey: "weeklyResetKnown"))
        let decoded = try JSONDecoder().decode(ClaudeUsage.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertTrue(decoded.sessionResetKnown)
        XCTAssertTrue(decoded.weeklyResetKnown)
    }

    func testFlagsSurviveEncodeDecode() throws {
        var usage = ClaudeUsage.empty
        usage.sessionResetKnown = false
        let decoded = try JSONDecoder().decode(ClaudeUsage.self, from: JSONEncoder().encode(usage))
        XCTAssertFalse(decoded.sessionResetKnown)
        XCTAssertTrue(decoded.weeklyResetKnown)
    }

    func testCopiesKeepTheFlags() {
        let copy = unknownUsage().respectingOverageOptOut(enabled: false).stampingPlan(noSessionLimit: false)
        XCTAssertFalse(copy.sessionResetKnown)
        XCTAssertFalse(copy.weeklyResetKnown)
    }

    // MARK: - Multi-profile icon

    func testMultiProfileBarsHaveNoElapsedTimeWithoutAReset() {
        let values = MultiProfileBarValues.make(for: unknownUsage(), showWeek: true, now: Date())
        XCTAssertEqual(values.primaryUsed, 42)
        XCTAssertEqual(values.secondaryUsed, 31)
        XCTAssertNil(values.primaryElapsed)
        XCTAssertNil(values.secondaryElapsed)
    }

    func testMultiProfileWeeklyOnlyBarHasNoElapsedTimeWithoutAReset() {
        var usage = unknownUsage()
        usage.planHasNoSessionLimit = true
        let values = MultiProfileBarValues.make(for: usage, showWeek: true, now: Date())
        XCTAssertEqual(values.primaryUsed, 31)
        XCTAssertNil(values.primaryElapsed)
    }

    func testMultiProfileKeepsTheWeeklyMarkerWhenOnlyTheSessionIsUnknown() {
        var usage = unknownUsage()
        usage.weeklyResetTime = Date().addingTimeInterval(3 * 86_400)
        usage.weeklyResetKnown = true
        let values = MultiProfileBarValues.make(for: usage, showWeek: true, now: Date())
        XCTAssertNil(values.primaryElapsed)
        XCTAssertEqual(values.secondaryElapsed ?? 0, 4.0 / 7.0, accuracy: 0.001)
    }

    // MARK: - Menu bar icon

    /// Kept alive for the whole run: freeing a MenuBarIconRenderer in the test host
    /// aborts on macOS 14 and 15 (back-deployed main-actor deinit).
    private static let renderers = AppThemeID.allCases.map { MenuBarIconRenderer(theme: $0.theme) }

    private func icon(
        _ renderer: MenuBarIconRenderer, _ usage: ClaudeUsage, style: MenuBarIconStyle,
        nextSessionTime: Bool, marker: Bool
    ) -> Data? {
        let config = MetricIconConfig(metricType: .session, isEnabled: true, iconStyle: style)
        var global = MenuBarIconConfiguration()
        global.showTimeMarker = marker
        global.showPaceMarker = marker
        global.usePaceColoring = false
        return renderer.createImage(
            for: .session, config: config, globalConfig: global, usage: usage, apiUsage: nil,
            isDarkMode: true, colorMode: .multiColor, singleColorHex: "#FFFFFF",
            showIconName: false, showNextSessionTime: nextSessionTime
        ).tiffRepresentation
    }

    func testMenuBarIconDrawsNoResetTimeOrMarkerWithoutAReset() {
        let unknown = unknownUsage(session: 90)
        var known = unknown
        known.sessionResetTime = Date().addingTimeInterval(2 * 3600 + 60)
        known.sessionResetKnown = true

        for renderer in Self.renderers {
            for style in [MenuBarIconStyle.battery, .progressBar] {
                let plain = icon(renderer, unknown, style: style, nextSessionTime: false, marker: false)
                XCTAssertNotNil(plain)
                XCTAssertEqual(icon(renderer, unknown, style: style, nextSessionTime: true, marker: true), plain)
                XCTAssertNotEqual(icon(renderer, known, style: style, nextSessionTime: true, marker: false), plain)
                XCTAssertNotEqual(icon(renderer, known, style: style, nextSessionTime: false, marker: true), plain)
            }
        }
    }

    // MARK: - Notifications

    func testThresholdAlertHasNoResetWithoutOne() {
        let settings = NotificationSettings(
            enabled: true, threshold75Enabled: true, threshold90Enabled: true, threshold95Enabled: true
        )
        let alert = NotificationManager.thresholdAlert(for: unknownUsage(session: 92), settings: settings, now: Date())
        XCTAssertEqual(alert?.threshold, 90)
        XCTAssertNil(alert?.resetTime)
    }

    func testAlertTextDoesNotEndInASpaceWithoutAReset() {
        for type in [NotificationManager.AlertType.sessionInfo, .sessionWarning, .sessionCritical] {
            let message = type.message(percentage: 92, resetTime: nil)
            XCTAssertTrue(message.contains("92.0%"), message)
            XCTAssertEqual(message, message.trimmingCharacters(in: .whitespaces))
        }
    }

    // MARK: - Reset detection

    private let profileId = UUID()
    private let start = Date(timeIntervalSinceReferenceDate: 812_354_400)

    private func reading(_ percentage: Double, resetsAt: Date?) -> ClaudeUsage {
        var usage = ClaudeUsage.empty
        usage.sessionPercentage = percentage
        usage.sessionResetTime = resetsAt ?? start.addingTimeInterval(40 * 3600)
        usage.sessionResetKnown = resetsAt != nil
        return usage
    }

    /// Feeds readings at hour offsets from `start`, as the refresh loop does, and
    /// returns the hour and percentage of each reset found.
    private func resets(_ readings: [(hour: Double, usage: ClaudeUsage)]) -> [String] {
        var tracker = ResetTracker(resetTime: \.knownSessionResetTime)
        var previous = ClaudeUsage.noReading
        var found: [String] = []
        for (hour, usage) in readings {
            let now = start.addingTimeInterval(hour * 3600)
            if let ended = tracker.observe(usage, previousUsage: previous, for: profileId, now: now) {
                XCTAssertLessThanOrEqual(ended.resetTime, now)
                found.append("\(hour)h: \(ended.usage.sessionPercentage)%")
            }
            previous = usage
        }
        return found
    }

    private func at(_ hour: Double) -> Date { start.addingTimeInterval(hour * 3600) }

    func testSessionEndingInAnIdleGapIsRecordedOnceWithItsOwnReading() {
        XCTAssertEqual(resets([
            (0, reading(20, resetsAt: at(5))),
            (4.9, reading(80, resetsAt: at(5))),
            (5.1, reading(0, resetsAt: nil)),
            (7, reading(0, resetsAt: nil)),
            (12, reading(1, resetsAt: at(17))),
            (13, reading(9, resetsAt: at(17)))
        ]), ["5.1h: 80.0%"])
    }

    func testUnknownReadingBeforeTheResetDoesNotHideIt() {
        XCTAssertEqual(resets([
            (4, reading(80, resetsAt: at(5))),
            (4.5, reading(82, resetsAt: nil)),
            (5.5, reading(3, resetsAt: at(10)))
        ]), ["5.5h: 80.0%"])
    }

    func testNextSessionAfterAGapIsRecordedToo() {
        XCTAssertEqual(resets([
            (4, reading(80, resetsAt: at(5))),
            (6, reading(0, resetsAt: nil)),
            (7, reading(30, resetsAt: at(12))),
            (12.1, reading(2, resetsAt: at(17)))
        ]), ["6.0h: 80.0%", "12.1h: 30.0%"])
    }

    func testSameWindowReportedAgainAfterItEndedIsNotRecordedTwice() {
        XCTAssertEqual(resets([
            (4, reading(80, resetsAt: at(5))),
            (5.1, reading(0, resetsAt: nil)),
            (5.2, reading(80, resetsAt: at(5))),
            (5.3, reading(1, resetsAt: at(10)))
        ]), ["5.1h: 80.0%"])
    }

    func testUnknownResetsAloneNeverCountAsAReset() {
        XCTAssertEqual(resets((0..<10).map { (Double($0) * 6, reading(50, resetsAt: nil)) }), [])
    }

    func testBackToBackSessionsAreRecorded() {
        XCTAssertEqual(resets([
            (4.9, reading(80, resetsAt: at(5))),
            (5.1, reading(1, resetsAt: at(10)))
        ]), ["5.1h: 80.0%"])
    }

    func testAChangedLoginStartsOver() {
        var tracker = ResetTracker(resetTime: \.knownSessionResetTime)
        XCTAssertNil(tracker.observe(reading(80, resetsAt: at(5)), previousUsage: .noReading, for: profileId, now: at(4)))
        // Changing the login clears the saved usage, so there is no previous reading.
        XCTAssertNil(tracker.observe(reading(0, resetsAt: nil), previousUsage: nil, for: profileId, now: at(6)))
        XCTAssertNil(tracker.observe(reading(1, resetsAt: at(12)), previousUsage: .noReading, for: profileId, now: at(7)))
    }

    func testProfilesAreTrackedSeparately() {
        var tracker = ResetTracker(resetTime: \.knownWeeklyResetTime)
        var usage = ClaudeUsage.empty
        usage.weeklyResetTime = at(5)
        XCTAssertNil(tracker.observe(usage, previousUsage: .noReading, for: profileId, now: at(4)))
        XCTAssertNil(tracker.observe(.noReading, previousUsage: usage, for: UUID(), now: at(6)))
        XCTAssertEqual(tracker.observe(.noReading, previousUsage: usage, for: profileId, now: at(6))?.resetTime, at(5))
    }

    // MARK: - Statusline

    func testCacheLeavesUnknownResetsEmpty() {
        let lines = StatuslineService.usageCacheContent(usage: unknownUsage(), profileName: nil).components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("UTILIZATION=42"))
        XCTAssertTrue(lines.contains("RESETS_AT="))
        XCTAssertTrue(lines.contains("WEEKLY_RESETS_AT="))
    }

    func testCacheWritesKnownResets() {
        var usage = ClaudeUsage.empty
        usage.sessionResetTime = Date(timeIntervalSince1970: 4_000_000_000)
        usage.weeklyResetTime = Date(timeIntervalSince1970: 4_000_500_000)
        let lines = StatuslineService.usageCacheContent(usage: usage, profileName: "Work").components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("RESETS_AT=2096-10-02T07:06:40Z"))
        XCTAssertTrue(lines.contains("WEEKLY_RESETS_AT=2096-10-08T02:00:00Z"))
        XCTAssertTrue(lines.contains("PROFILE_NAME=Work"))
    }

    /// Runs the installed script in a throwaway HOME, with a fresh cache that has no resets.
    private func runScript(input: String, environment: [String: String] = [:]) throws -> String {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("statusline-test-\(UUID().uuidString)")
        let claudeDir = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let config = """
        SHOW_USAGE=1
        SHOW_USAGE_LABEL=1
        SHOW_PROGRESS_BAR=1
        SHOW_PACE_MARKER=1
        SHOW_RESET_TIME=1
        SHOW_WEEKLY=1
        SHOW_WEEKLY_LABEL=1
        SHOW_WEEKLY_RESET_TIME=1
        USE_24_HOUR_TIME=1
        COLOR_MODE=monochrome
        """
        try config.write(to: claudeDir.appendingPathComponent("statusline-config.txt"), atomically: true, encoding: .utf8)
        try StatuslineService.usageCacheContent(usage: unknownUsage(), profileName: nil)
            .write(to: claudeDir.appendingPathComponent(".statusline-usage-cache"), atomically: true, encoding: .utf8)
        let script = claudeDir.appendingPathComponent("statusline-command.sh")
        try StatuslineService.shared.bashScript.write(to: script, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"].merging(environment) { $1 }
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()
        stdin.fileHandleForWriting.write(Data(input.utf8))
        stdin.fileHandleForWriting.closeFile()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: output, as: UTF8.self)
    }

    private func rateLimits(_ reset: Int) -> String {
        "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":40,\"resets_at\":\(reset)},\"seven_day\":{\"used_percentage\":31,\"resets_at\":\(reset)}}}"
    }

    /// Whole minute, so the script's rounding and DateFormatter agree.
    private var nextResetEpoch: Int { (Int(Date().timeIntervalSince1970) / 60 + 125) * 60 }

    func testScriptShowsNoResetWhenNobodyReportsOne() throws {
        let output = try runScript(input: "{}")
        XCTAssertTrue(output.contains("Usage: 42%"), output)
        XCTAssertTrue(output.contains("Weekly: 31%"), output)
        XCTAssertFalse(output.contains("→"), output)
        XCTAssertFalse(output.contains("┃"), output)
    }

    func testScriptFallsBackToTheResetOnStdin() throws {
        let reset = nextResetEpoch
        let output = try runScript(input: rateLimits(reset))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        let expected = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(reset)))
        XCTAssertEqual(output.components(separatedBy: expected).count - 1, 2, "expected \(expected) twice in: \(output)")
        XCTAssertTrue(output.contains("┃"), output)
    }

    func testScriptIgnoresAPastResetOnStdin() throws {
        XCTAssertFalse(try runScript(input: rateLimits(1_700_000_000)).contains("→"))
    }

    func testScriptIgnoresStdinInASessionWithItsOwnConfigDir() throws {
        let output = try runScript(input: rateLimits(nextResetEpoch), environment: ["CLAUDE_CONFIG_DIR": "/nonexistent"])
        XCTAssertTrue(output.contains("Usage: 42%"), output)
        XCTAssertFalse(output.contains("→"), output)
    }
}
