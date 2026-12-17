import XCTest
@testable import Claude_Usage

/// `resets_at` arrives both with fractional seconds ("2026-11-03T02:10:00.133519+00:00")
/// and without ("2026-12-23T09:00:00+00:00"). A value that fails to parse used to fall
/// back to "next Monday 12:59 local", which put the weekly time marker days off.
@MainActor
final class UsageResetTimeParsingTests: XCTestCase {

    private func parse(_ json: String) throws -> ClaudeUsage {
        try ClaudeAPIService.parseUsageResponse(Data(json.utf8))
    }

    private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    // Abridged from the /api/oauth/usage response of 2026-12-17.
    func testWeeklyResetWithoutFractionalSeconds() throws {
        let usage = try parse("""
        {
          "five_hour": null,
          "seven_day": {"utilization": 1.0, "resets_at": "2026-12-23T09:00:00+00:00"},
          "limits": [
            {"kind": "weekly_all", "percent": 1, "resets_at": "2026-12-23T09:00:00+00:00"},
            {"kind": "weekly_scoped", "percent": 4, "resets_at": "2026-12-23T09:00:00+00:00",
             "scope": {"model": {"id": null, "display_name": "Fable"}}}
          ]
        }
        """)

        XCTAssertEqual(usage.weeklyResetTime, utc(2026, 12, 23, 9))
        XCTAssertEqual(usage.fableWeeklyResetTime, utc(2026, 12, 23, 9))
    }

    func testSessionAndScopedResetsWithoutFractionalSeconds() throws {
        let usage = try parse("""
        {
          "five_hour": {"utilization": 12, "resets_at": "2026-12-17T05:00:00+00:00"},
          "seven_day": {"utilization": 30, "resets_at": "2026-12-23T09:00:00Z"},
          "seven_day_sonnet": {"utilization": 5, "resets_at": "2026-12-23T09:00:00+00:00"}
        }
        """)

        XCTAssertEqual(usage.sessionResetTime, utc(2026, 12, 17, 5))
        XCTAssertEqual(usage.weeklyResetTime, utc(2026, 12, 23, 9))
        XCTAssertEqual(usage.sonnetWeeklyResetTime, utc(2026, 12, 23, 9))
    }

    func testResetWithFractionalSecondsStillParses() throws {
        let usage = try parse("""
        {
          "five_hour": {"utilization": 12, "resets_at": "2026-12-17T05:00:00.133519+00:00"},
          "seven_day": {"utilization": 30, "resets_at": "2026-12-23T09:00:00.5+00:00"}
        }
        """)

        XCTAssertEqual(usage.sessionResetTime.timeIntervalSince1970,
                       utc(2026, 12, 17, 5).timeIntervalSince1970 + 0.133, accuracy: 0.01)
        XCTAssertEqual(usage.weeklyResetTime.timeIntervalSince1970,
                       utc(2026, 12, 23, 9).timeIntervalSince1970 + 0.5, accuracy: 0.01)
    }
}
