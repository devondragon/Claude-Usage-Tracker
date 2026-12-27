# Codex profiles: keyring logins and multiple Codex folders

Status: approved by Devon on December 26, 2026.

## Intent

Codex profiles only work when `~/.codex/auth.json` exists. With
`cli_auth_credentials_store = "keyring"` Codex stores its login in the macOS
Keychain and there is no such file, so setup fails. People with more than one
Codex login (one `CODEX_HOME` per account) also cannot track them side by side.

## Goals

- Track a Codex login regardless of which credential store Codex uses.
- Track several Codex folders at once, one per profile, all refreshing
  regardless of which profile is active.
- Show plans that have no rate-limit windows as such, without invented numbers.

## Non-goals

- Reading, writing, or refreshing Codex's Keychain items.
- Installing per-profile `codex-<name>` launcher commands.
- Changing pasted-credential profiles or the existing `auth.json` path.

## Facts this rests on (checked with codex-cli 0.180.0)

- Codex keys its item by service `Codex Auth`, account `cli|` plus the first 16
  hex characters of SHA-256 of the canonical `CODEX_HOME` path.
- The item's access list trusts only the `codex` binary and OpenAI's team ID.
  Another app reading the secret triggers a password prompt. Looking up the
  item's attributes does not.
- `codex app-server` speaks newline-delimited JSON-RPC over stdio. After
  `initialize` and `initialized`, `account/read` returns email and plan, and
  `account/rateLimits/read` returns windows and credits. It worked for two
  keyring homes with a minimal environment, in about 1.5 seconds each.
- An enterprise plan (`ent26`) returned `primary: null` and `secondary: null`
  with only a credit balance.

## Approaches

1. Ask Codex through `codex app-server` (chosen). Works with every credential
   store, shows no prompt, and leaves token refresh to Codex. Requires the
   `codex` binary, and the command is labeled experimental.
2. Read the Keychain item from this app. Has no binary dependency, but prompts
   for each item, and would have to refresh and write back tokens Codex owns.
3. Read it through `/usr/bin/security`. Same prompts as 2, and "Always Allow"
   would let any process running `security` read the token.

## Design

- `Profile` gains an optional Codex folder path. Nil means the default folder
  (`$CODEX_HOME`, else `~/.codex`), so existing profiles are unchanged. It is a
  path, not a secret, and is stored in the plist.
- Credential order for a Codex profile: pasted credentials, then `auth.json` in
  the profile's folder, then `codex app-server` with `CODEX_HOME` set to it.
- `config.toml` (`chatgpt_base_url`) and token write-back use the profile's
  folder too.
- The rule that reserves a shared login for the active profile applies per
  folder: only profiles pointing at the same folder compete for it.
- The credentials check used by the UI stays synchronous and prompt-free: it
  looks for `auth.json` or the Keychain item's attributes.
- The app-server process is started per fetch and killed on timeout. Failures
  distinguish: `codex` not found, not signed in, and no valid response.
- Settings and the setup wizard list discovered `~/.codex*` folders with the
  signed-in email, plus "Choose...".
- When a response has neither window, the popover shows "No rate limits
  reported" and the credits line, and no session or weekly percentage, reset
  time, notification, or history entry is produced from it.

## Left to the builder

Type names, binary search order, timeout length, and how the menu bar icon
draws a profile without windows.
