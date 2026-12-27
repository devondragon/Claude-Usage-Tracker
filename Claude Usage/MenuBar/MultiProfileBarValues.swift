//
//  MultiProfileBarValues.swift
//  Claude Usage
//
//  The values one profile's multi-profile menu bar icon draws. Normally a
//  session bar plus a weekly bar; a spend-limited profile draws one monthly
//  spend bar instead, and a plan with no 5-hour limit (Max 20x / Ultra)
//  draws one weekly bar. The Show Session and Show Week settings pick
//  which of the session and weekly bars a profile draws.
//

import Foundation

struct MultiProfileBarValues: Equatable {
    /// Used percentage for the first bar (session, weekly, or spend).
    let primaryUsed: Double
    /// Share of the period elapsed, or nil when the provider reported no reset time.
    let primaryElapsed: Double?
    /// Used percentage for the second bar, or nil when there is none.
    let secondaryUsed: Double?
    let secondaryElapsed: Double?
    /// The first bar is monthly spend.
    let isSpend: Bool

    /// The profile label to draw. Multi-profile icons show at most three
    /// characters, so the spend marker replaces the third: "Tribe" -> "Tr$".
    static func label(for profileName: String, isSpend: Bool) -> String {
        isSpend ? "\(profileName.prefix(2))$" : profileName
    }

    /// - Parameters:
    ///   - showSession: Draw the session value. Off means weekly only.
    ///   - showWeek: Draw the weekly value next to the session value.
    ///
    /// Every profile always draws at least one value:
    /// - A spend-limited profile draws its spend bar whatever the toggles say.
    /// - A plan with no session limit draws its weekly bar whatever the
    ///   toggles say, since an always-empty session bar says nothing.
    /// - With session hidden, the weekly bar is drawn alone. If the response
    ///   had no weekly limit at all, the session bar is drawn instead.
    /// - Both toggles off (the settings UI prevents it) draws the session bar.
    static func make(
        for usage: ClaudeUsage,
        showSession: Bool = true,
        showWeek: Bool,
        now: Date
    ) -> MultiProfileBarValues {
        if usage.isSpendLimited {
            return MultiProfileBarValues(
                // Spend can exceed the cap; the bar draws full at most.
                primaryUsed: min(usage.spendPercentage, 100),
                primaryElapsed: SpendPeriod.containing(now).elapsedFraction(at: now),
                secondaryUsed: nil,
                secondaryElapsed: nil,
                isSpend: true
            )
        }

        let weekElapsed = UsageStatusCalculator.elapsedFraction(
            resetTime: usage.knownWeeklyResetTime,
            duration: Constants.weeklyWindow,
            showRemaining: false
        )

        let weeklyOnly = usage.planHasNoSessionLimit
            || (!showSession && showWeek && usage.hasWeeklyWindow)
        if weeklyOnly {
            return MultiProfileBarValues(
                primaryUsed: usage.weeklyPercentage,
                primaryElapsed: weekElapsed,
                secondaryUsed: nil,
                secondaryElapsed: nil,
                isSpend: false
            )
        }

        let sessionElapsed = UsageStatusCalculator.elapsedFraction(
            resetTime: usage.knownSessionResetTime,
            duration: Constants.sessionWindow,
            showRemaining: false
        )
        // Reaching here with session hidden means there is no weekly value to
        // fall back on, so the session bar is drawn alone.
        let withWeek = showSession && showWeek
        return MultiProfileBarValues(
            primaryUsed: usage.effectiveSessionPercentage,
            primaryElapsed: sessionElapsed,
            secondaryUsed: withWeek ? usage.weeklyPercentage : nil,
            secondaryElapsed: withWeek ? weekElapsed : nil,
            isSpend: false
        )
    }
}
