# Upstream triage and fix plan (2026-11-01)

Source: `hamed-elfayome/Claude-Usage-Tracker` as of 2026-11-01. Upstream `main` is at `588775e` (August 31, 2026), the same commit as this fork. There are 46 open issues and 22 open PRs. No upstream PR has a review, and most have no CI run. The maintainer's last issue reply was in late August.

Several issue comments cite fixes in `duncanleung/claude-account-switcher` (`7dc7ff0`, `a308423`, `edf8432`). That repo is not public, so those commits can't be pulled. The upstream PRs listed below are the usable sources.

## Decisions and order for this fork

Devon uses multiple profiles and auto-start. Decided on 2026-11-01:

- Bundle ID `com.devondragon.ClaudeUsage`, with a one-time import of profiles and settings from the upstream `HamedElfayome.Claude-Usage` defaults on first launch.
- Sparkle auto-update turned off for now. Own signed releases may come later.
- Auto-start gets new controls: active hours/schedule, respect the weekly limit, start through the Claude Code CLI instead of a claude.ai chat, and a configurable model and message.

Work order:

1. Phase 0 (fork identity).
2. Multi-profile fixes: #337 (PR #338), #331 (PR #345) together with #355, #335, PR #276.
3. Auto-start: fix #334 first, then the new controls. Write a short design doc before coding, since PR #349 overlaps.
4. The rest of phase 2, then phase 3.

## Status (updated 2026-12-26)

Done and merged into this fork's `main` (fork PRs #1 to #7, #9, and #10):

- Phase 0, fork identity (#2). Bundle ID, settings import, own Keychain names, Release signing with team `NLLX25D2J2`, Sparkle off, upstream pings and prompts removed.
- #337 history disk writes (#3). Upstream PR #338 plus two more fake-reset causes: the `now + 5h` placeholder for an idle session, and the billing `resets_at` parse falling back to `Date()`.
- #335 follow-up (#4). Cached usage of a non-active profile no longer feeds reset detection or history. #335 itself (a non-active Codex profile on the shared `auth.json` is not polled) is by design.
- #331 and #355 (#5). Upstream PR #345 plus pinned-entry handling, a stale-copy save in `activateProfile`, and auto-switch trying the next candidate.
- PR #276 (#6). CLI OAuth profiles use the OAuth usage endpoint for per-model quotas.
- Linking profiles to logged-in Claude Code config dirs (#7). Design: `2026-11-01-claude-code-accounts.md`. Pinned profiles are read-only.
- #334 empty auto-start chats (#9). The temporary conversation is deleted on failure too, chat requests send browser headers, and attempts are limited per profile (3 attempts 5 and 10 minutes apart, then a 5 hour pause, stored in UserDefaults). Chosen over upstream PR #349; its weekly-limit gate moves into the controls design. Not tested against a live claude.ai account.
- Monthly spend display for spend-limited accounts (Enterprise seats) (#10). Design `2026-11-02-monthly-spend-design.md`, plan `2026-11-02-monthly-spend-plan.md`. #356 (Ultra, no 5-hour limit) is still open: a Max account with no session running also returns `five_hour: null`, so a single response cannot tell the two apart.

Auto-start schedules merged as fork PR #12.

Upstream is active again and released v3.4.0 on 2026-11-13. Its Homebrew cask, left installed from before the fork, replaced `/Applications/Claude Usage.app` on 2026-11-14; the cask and tap were removed on 2026-11-16. A review of v3.3.0..v3.4.0 split the useful upstream changes into batches:

1. Merged as fork PR #19: #319 cf_clearance, #266 organization selection, #333 macOS 26 backgrounds, #316 compact dot spacing, 429 with only weekly headers. Upstream's `hasSessionLimit` is not ported: it treats an idle Max account (`five_hour: null`, weekly-only `limits`) as a plan without a session limit.
2. Statusline, protection only (Devon does not use the app's statusline; Devon's own lives at `~/.claude/statusline-command.sh`): #321 and #191, plus guards so the app never replaces or unhooks a statusline of the user's own. #322 (stale fallback) and the `five_hour: null` throw in the fetch script are skipped.
3. Merged as fork PR #21: menu bar recolor (PR #315), single instance plus a warning when the upstream app is running (PR #344), used/remaining labels (#269), "no limits reported" (#312), Codex Pro (#342), lone Codex profile (#335).
4. Merged as fork PR #23: notch HUD fixes (PR #343, PR #284), 8 commits cherry-picked unchanged. Existing http `SessionStart` hooks now report as legacy and offer a reinstall.
5. Next: weekend pace (PR #327) with PR #370, Fable weekly metric (#318), prompt-cache statusline segment (PR #332). Upstream #367 (working hours for pace) overlaps weekend pace.

Upstream after v3.4.0 (reviewed 2026-11-20; no new commits on `main` or `next-release`):

- PR #364 (#363, a profile with a dead saved login could never be switched to and re-linked): merged as fork PR #22, with the fork's cancel-path reload kept. A switch the user starts asks "Switch Anyway?"; auto-switch still cancels.
- #366 (VM_ALLOCATE memory growth, about 900 MB after 6 days): not seen in the fork. After 14 hours the `/Applications` copy had an 85 MB footprint and no growing VM_ALLOCATE regions. Check again after several days of uptime.
- PR #365 (multi-team tracking, +13,351 lines, mostly `.lean/` agent files, never built in Xcode): skipped.
- #362 (two accounts show the same usage) and #367 have no PRs.

Upstream review 2026-11-30 (still no new commits after v3.4.0):

- PR #371 (#366, a Keychain read-back of every profile secret on every refresh): ported unchanged. The `/Applications` copy showed no `VM_ALLOCATE` growth after 12.5 hours, but the PR also drops one Keychain read per secret per refresh on the main actor.
- #374 (menu bar icons blurry when a 1x display is the main screen, no PR): fixed in the fork by drawing icons with `NSImage(size:flipped:drawingHandler:)`.
- #373 (multi-profile: hide the session value, no PR): the fork adds a Show Session toggle.
- PR #370 (pace markers on the Fable and Sonnet weekly bars): needs weekend pace, so it moves into batch 5.
- PR #372 (monthly spend limit from `/usage`): the fork already does this (#10). #375 (Enterprise spend shows $0.00) is in upstream's `/usage/spend` call, which the fork does not make.
- Skipped: PR #368 (SuperGrok), PR #378 (Google Antigravity), PR #369 (Russian), #376 (reasoning effort in the app's statusline).

Upstream review 2026-12-09 (still no new commits after v3.4.0):

- PR #381, commit `41475abd` (multi-profile items about 1.5 times as wide as other menu bar items, because AppKit's own padding came on top of the app's 32pt grid): ported as fork PR #28. The upstream test called the profile-icon API from the PR's other commit, so the fork's copy uses the fork's renderer signatures and runs for every theme. The profile-icon half of #381 (#379) is not ported; take it only if per-profile icons are wanted.
- PR #383 (working hours and a "Limiting Quota" metric, +3,599 lines): implements #367. Too large to merge, but its rule for picking the limiting quota (earliest predicted exhaustion, not the highest percentage) is input for batch 5.
- PR #382 (provider first, one active profile per provider, +3,632/-1,042 in 71 files): skipped. It replaces Multi-Profile Display and rewrites profile storage and the Settings tree.
- #366: a commenter tied the VM_ALLOCATE growth to builds signed with a Team ID (the login-keychain path). The `/Applications` copy (team `NLLX25D2J2`, with PR #371) had a 96 MB footprint and 5 untagged regions after 2 days of uptime. Its peak footprint was 564 MB at some earlier point, cause unknown.
- #384 (popover renders white on macOS 26.7.3, no PR): not yet checked in the fork. The fork has the macOS 26 background fix (#333).

Upstream review 2026-12-26 (v3.5.0, released 2026-12-20, plus open PRs up to #410):

- Ported, one fork PR each: #346 reopen opens Settings (#31), PR #409 API key names (#32), #384 popover background (#33), PR #386 crash on profile switch (#34), #362 another account's usage (#35), PR #394 open pipes (#36), the load-safety part of PR #382 (#37), and #391 unknown reset times (#39).
- Fork-only: API responses and session cookies were cached on disk, which caused a macOS disk-writes report of 2.1 GB in 12.7 hours (#38). A race in `NotchHookServerTests` is fixed in #40.
- Already in the fork: #363, #366, #373, #374, #391's date parsing, and the spacing half of PR #381.
- Skipped: the Gemini, Grok, Antigravity, Muse, and Mistral providers, the rest of PR #382, profile icons (#379), Russian, and reasoning effort in the statusline (#376). `87037e5` and `fffd207` (crashes on macOS 15 when views or the icon renderer are freed) are optional.
- PR #383 (working hours and limiting quota) is merged upstream. Start batch 5 from it instead of PR #327.
- A profile with a provider the fork doesn't know loads as a Claude profile and is saved that way, as upstream does. This matters only for profiles written by upstream v3.5.0.

Later: Keep Awake, desktop widgets, Persian. Skipped: sponsor placement, macOS 13 target, upstream's monthly spend design (#287, #325).

Max 20x is Ultra (same plan), so matching `max_20x` as a plan without a session limit is correct.

Open loose ends:

- CI runs on the fork now (first runs on PR #9, 2026-11-02).
- Hosted tests launched the real app with real settings (menu bar items, refresh timers, API calls). Fixed on `feat/monthly-spend` with an XCTest guard in `AppDelegate`.
- Not exercised by hand yet: switching between profiles (#5), linking, unlinking and switching linked profiles (#7), the "Switch Anyway?" prompt (#22), and the notch HUD with live sessions (#23).
- Devon's Tribe and Lumena profiles have no credentials in the fork. Link them in Settings > CLI Account > Claude Code accounts.
- History files (12 to 27 MB) are pruned the first time a snapshot is recorded, not at launch. Backups were taken on 2026-11-01 in that session's scratchpad.
- The login keychain holds about 5,229 `Claude Code-credentials-<hash>` entries left by temporary config dirs. Cleanup deletes Claude Code's items, so it needs Devon's go-ahead.
- `ClaudeCodeSyncService` Keychain reads run on the main actor, and each can block for up to 3 s when `security` hangs. Move them off the main actor in their own PR.
- Devon's daily copy is `/Applications/Claude Usage.app`, installed from `main` with `scripts/install-local.sh` (2026-11-02). The `Claude-Usage-Tracker-local` worktree and the upstream app are gone (upstream app moved to the Trash).

## How to take upstream PRs

Fetch each with `git fetch upstream pull/<N>/head:<branch>` (after adding the `upstream` remote), rebase onto our `main`, review it as if it were new code, run the build and tests, and open it as a PR on this fork with the original author credited in the description. One fix per branch and PR.

## Phase 0: fork identity (before running our build day to day)

A build of this fork currently shares the bundle ID, UserDefaults, Keychain items, Sparkle feed, and heartbeat endpoint with the upstream app. Sparkle will offer upstream releases over our build.

1. Change `PRODUCT_BUNDLE_IDENTIFIER` (app and tests) and import settings from the upstream bundle's defaults once.
2. Disable Sparkle (own feed later).
3. Remove or repoint `HeartbeatService`.
4. Set `DEVELOPMENT_TEAM` and decide on signing. Unsigned builds keep profile secrets in the plaintext `profiles_v3` plist, so a stably signed local build matters if credentials should live in the Keychain.
5. Disable or rewrite the release, appcast, and Homebrew workflows (they target upstream's secrets, gh-pages, and tap).

## Phase 1: bugs that cause damage outside the app

| Issue | Problem | Source of fix |
|---|---|---|
| #337 | Usage history detects a "reset" on nearly every poll and rewrites the whole history file each refresh. Reported 10 to 17 GB/hour of disk writes and a 47 MB file. | Done: fork PR #3. |
| #331 | On profile switch, a failed `invalid_grant` refresh still writes the dead CLI snapshot into the `Claude Code-credentials` Keychain entry, logging out every running Claude Code session. | Done: fork PR #5. |
| #355 | Switching to a profile pinned to a custom `CLAUDE_CONFIG_DIR` Keychain entry overwrites the default entry. Re-sync on a pinned profile reads the default entry instead of the pinned one. | Done: fork PR #5. |
| #334 | Auto-start creates an empty Haiku chat on claude.ai every ~5 minutes when the init message fails. | Done: fork PR #9. |
| #321 | Every launch overwrites `~/.claude/statusline-command.sh` and `fetch-claude-usage.swift` with no diff check or backup, losing user edits. | No PR. Write fix: only rewrite when content differs, and keep a backup of a modified script. |

## Phase 2: wrong numbers on current plans and setups

| Issue | Problem | Source of fix |
|---|---|---|
| #356 | Ultra plan has no 5-hour limit (`five_hour: null`). The app shows a 0% session bar with a reset that never arrives, and the statusline fetch script throws. Same parsing in `ClaudeAPIService` (~L800), `AutoStartSessionService` (~L248), `StatuslineService` (~L59). | No PR. Write fix: represent "no session limit" explicitly and hide session UI. |
| (Codex) | Codex Pro also has no 5-hour limit. | PR #342 (+360/-72). Solve #356 and this with one "has session limit" concept instead of two provider-specific paths. |
| #335 | Multi-profile display never polls non-active profiles, so their numbers freeze. | Cached-value part done: fork PR #4. Not polling a non-active profile without its own credentials is by design (#290). |
| #276 (PR) | Per-model weekly bars (Fable/Opus/Sonnet) stay at 0% for CLI OAuth profiles because that path reads rate-limit headers only. | Done: fork PR #6. Possibly explains #317. |
| #319 | Cloudflare `cf_clearance` is a partitioned cookie that `HTTPCookieStorage.cookies(for:)` doesn't return, giving E3006 on every refresh behind VPNs. | PR #320 (+144/-5, CI passing, has tests). |
| #322 | Statusline drops the usage segment when the cache is older than 300 s, which happens in normal use. | No PR yet (Ghost-9 offered to write one; ymendel has a patch in a config repo). Write fix alongside #321. |
| #333 | Stack-overflow crash on macOS 26 in SwiftUI material rendering (detached popover and settings windows). | PR #279 opts out of Liquid Glass app-wide via `UIDesignRequiresCompatibility`. The alternative is extending the existing layout reentrancy guard to those windows. Decide which. |
| #325 | Team plans: "Extra Usage" shows the org total, not the member's own credits. | PR #288 adds a member month-to-date spend row (+517/-1). Partly a feature; at minimum relabel the row as org-wide. |

## Phase 3: small, low-risk PRs

- PR #344: quit if another copy is already running (+24). Useful while both upstream and fork builds are installed.
- PR #343: install the notch `SessionStart` hook as a `command` hook, since Claude Code ignores `http` hooks on `SessionStart`.
- PR #284: notch HUD session naming and display fixes.
- PR #315: recolor menu bar digits when the menu bar tint changes.

## Reports too thin to act on now

#340, #341, #348, #351 (blank templates or "doesn't track"), #317, #312, #266, #274, #230, #226. Several may be explained by #337, #276, #356, or #319. Revisit after phases 1 and 2. #346 (icon removed by Cmd-drag on macOS 26.4): the code already forces `isVisible = true`, so this is likely the macOS 26 System Settings > Menu Bar toggle; consider reopening Settings when the app is relaunched with no visible status item.

## Feature requests (for the customization phase)

Fable weekly usage in menu bar and statusline (#318, #323), exclude weekends from pace (#326, PR #327), API credits in menu bar (#352), multi-profile font size and labels (#347), local read-only usage endpoint (#314), WidgetKit widgets (PR #304), reset countdown segment (#311), ahead-of-budget display (#306).
