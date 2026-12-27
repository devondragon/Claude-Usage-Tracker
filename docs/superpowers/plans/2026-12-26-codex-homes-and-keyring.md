# Codex Folders and Keyring Logins Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Codex profiles work with any Codex credential store, and each profile can track its own Codex folder.

**Architecture:** `CodexHome` resolves a profile's folder and answers "is there a login here" without a prompt. `CodexCLIClient` runs `codex app-server` for one folder and returns its account or limits. `CodexUsageProvider` picks between pasted credentials, `auth.json`, and the CLI client.

**Tech Stack:** Swift 5 mode, SwiftUI, Security.framework (attribute lookup only), XCTest.

**Spec:** `docs/superpowers/specs/2026-12-26-codex-homes-and-keyring-design.md`

## Global Constraints

- Never read, write, or refresh a `Codex Auth` Keychain secret. Attribute lookups only.
- Existing profiles decode unchanged; a nil folder means `$CODEX_HOME`, else `~/.codex`.
- UI and core managers check capability flags, never `provider == .codex`.
- The app target defaults to MainActor isolation; process work must be `nonisolated`.
- New strings go in all 14 lprojs; `scripts/validate_localizations.sh` must pass.
- US English, no em dashes in new copy, no attribution lines in commits.

## Review Focus

- `codex` exits at once (missing folder): the app gets an error and is not killed by SIGPIPE. Task 2.
- `codex` hangs, or leaves a child holding stdout open: the fetch ends at the timeout. Task 2.
- A leftover `auth.json` in a folder set to `keyring`: the CLI is used, not the stale file. Task 3.
- Two profiles on the same folder through a symlink: treated as one shared login. Task 1 and 3.
- Changing a profile's folder: the old account's numbers do not stay on screen or enter history. Task 4.

---

### Task 1: Codex folder on the profile

**Files:** Create `Claude Usage/Shared/Services/Providers/Codex/CodexHome.swift`, `Claude UsageTests/CodexHomeTests.swift`. Modify `Shared/Models/Profile.swift`.

**Produces:**
- `Profile.codexHomePath: String?` (init parameter after `codexCredentialsJSON`, encoded in the plist)
- `nonisolated struct CodexHome: Hashable, Identifiable, Sendable` with `init(url: URL)` (canonicalized with `realpath`, as Codex does), `path`, `authFileURL`, `configURL`, `displayPath`, `keychainAccount`, `usesAuthFile`, `hasLogin`
- `static func defaultHome(env:) -> CodexHome`, `static func home(for: Profile) -> CodexHome`, `static func discover(in: URL, including: [CodexHome]) -> [CodexHome]`
- `static func configValue(_ key: String, in: String) -> String?`, moved from `CodexAPIService.parseChatGPTBaseURL`, which calls it

- [ ] Tests: `/Users/devon/.codex` hashes to `cli|a08c84e10789b658` (path need not exist); a symlinked folder equals its target; `discover` finds `.codex` and `.codex-work` holding `config.toml` or `auth.json`, skips `.codex-empty` and files, and keeps `including` entries; `usesAuthFile` is false with no file, true with a file, false with a file plus `cli_auth_credentials_store = "keyring"`; `codexHomePath` round-trips, and a profile without the key decodes to nil.
- [ ] Run and see them fail to compile; implement; run and see them pass; commit.

`hasUsageCredentials` and `hasAnyCredentials` for Codex become: pasted credentials, or an explicit `codexHomePath` (same rule as `customKeychainServiceName`), or `CodexHome.home(for: self).hasLogin`.

### Task 2: Codex app-server client

**Files:** Create `CodexCLIClient.swift` in the Codex provider folder, `Claude UsageTests/CodexCLIClientTests.swift`. Modify `ClaudeCLIPing.swift` (`loginShellLookup(command: String = "claude")`).

**Produces:**
- `nonisolated struct CodexCLIClient: Sendable { init(executable: String, timeout: TimeInterval = 20) }`
- `func rateLimits(home: CodexHome) async throws -> Data` and `func account(home: CodexHome) async throws -> CodexCLIAccount?` (`email`, `planType`)
- `enum CodexCLIError: Error { case notInstalled, notSignedIn, failed(String) }`
- `CodexUsageResponse.init?(appServerResult: Data)`

Requests are written up front and stdin stays open until the reply arrives. Read stdout with `poll` against a deadline. Set `F_SETNOSIGPIPE` on the write end.

- [ ] Tests use a fake `codex` shell script: normal reply preceded by a notification; `CODEX_HOME` passed through; "authentication required" error maps to `.notSignedIn`; immediate exit 1 maps to `.failed`; a script that sleeps in a child times out within timeout + 3 s; null windows and string balance decode; 300 and 10080 minute windows map to 18000 and 604800 seconds.
- [ ] Fail, implement, pass, commit.

### Task 3: Provider uses the folder

**Files:** Modify `CodexAuthService.swift`, `CodexAPIService.swift`, `CodexUsageProvider.swift`, `CodexProviderTests.swift`, `Localizable.strings` (errors).

**Produces:** `loadFromAuthFile(in: CodexHome)`, `writeBackToAuthFile(_:in:)`, `usageURL(home:configContents:)`, `CodexUsageProvider.mayUseSharedLogin(_:activeProfileId:profiles:)` replacing `mayUseSharedAuthFile`.

- [ ] Tests: two profiles without pasted credentials but with different folders both return true while inactive; same folder (one through a symlink) returns false for the inactive one; the four existing sharing tests still pass under the new name; `mapToUsage` with no windows gives `hasNoUsageWindows == true` and keeps the credits; one window sets only that flag; write-back lands in the given folder.
- [ ] Fail, implement, pass, commit.

### Task 4: Folder picker in Settings and the wizard

**Files:** Create `Views/Settings/Credentials/CodexHomePicker.swift`. Modify `CodexAccountView.swift`, `SetupWizardView.swift`, `CodexHome.swift` (`Profile.selectingCodexHome(_:)`), all `Localizable.strings`.

**Produces:** `CodexHomePicker(selection: CodexHome, onSelect: (CodexHome) -> Void)`, listing folder, email or "Not signed in", and a "Choose..." button (`NSOpenPanel`, hidden files shown). `Profile.selectingCodexHome(_:) -> Profile` sets the path and clears `claudeUsage` when the folder changes.

- [ ] Test `selectingCodexHome`: a different folder clears usage; the same folder keeps it.
- [ ] Fail, implement, pass. Build, validate localizations, commit.

### Task 5: Docs and end-to-end check

- [ ] Update `README.md`, `CHANGELOG.md`, `CLAUDE.md`, and `docs/ADDING_A_PROVIDER.md`.
- [ ] Run the full test suite, then fetch both real folders through the built code.
- [ ] Review the whole branch, fix findings, push, open the PR.
