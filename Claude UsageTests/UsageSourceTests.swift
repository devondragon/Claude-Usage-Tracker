import XCTest
@testable import Claude_Usage

/// A fetched result only counts for the account it was fetched from.
@MainActor
final class UsageSourceTests: XCTestCase {
    private func codex(_ path: String?, json: String? = nil, id: UUID = UUID()) -> Profile {
        Profile(id: id, name: "Work", provider: .codex, codexCredentialsJSON: json, codexHomePath: path)
    }

    func testSameSource() {
        let base = codex("/nonexistent/.codex-a")
        var renamed = base
        renamed.name = "Renamed"
        XCTAssertTrue(renamed.hasSameUsageSource(as: base))
        XCTAssertTrue(codex(nil).hasSameUsageSource(as: codex(CodexHome.defaultHome().path)))
        // A token refresh rewrites pasted credentials without changing the account.
        XCTAssertTrue(codex(nil, json: "{\"a\":1}").hasSameUsageSource(as: codex(nil, json: "{\"a\":2}")))
    }

    func testDifferentSource() {
        let base = codex("/nonexistent/.codex-a")
        XCTAssertFalse(codex("/nonexistent/.codex-b").hasSameUsageSource(as: base))
        XCTAssertFalse(codex("/nonexistent/.codex-a", json: "{}").hasSameUsageSource(as: base))
    }

    func testResultIsDroppedAfterAFolderChangeOrProfileSwitch() {
        let fetched = codex("/nonexistent/.codex-a")
        XCTAssertTrue(MenuBarManager.shouldApplyResult(fetchedFor: fetched, to: fetched))
        XCTAssertFalse(MenuBarManager.shouldApplyResult(
            fetchedFor: fetched, to: codex("/nonexistent/.codex-b", id: fetched.id)))
        XCTAssertFalse(MenuBarManager.shouldApplyResult(fetchedFor: fetched, to: codex("/nonexistent/.codex-a")))
        XCTAssertFalse(MenuBarManager.shouldApplyResult(fetchedFor: fetched, to: nil))
    }

    func testDroppedUsageLeavesTheScreen() {
        var profile = codex("/nonexistent/.codex-a")
        profile.claudeUsage = .empty
        XCTAssertFalse(MenuBarManager.shouldDiscardShownUsage(for: profile))

        profile.claudeUsage = nil
        XCTAssertTrue(MenuBarManager.shouldDiscardShownUsage(for: profile))
    }
}
