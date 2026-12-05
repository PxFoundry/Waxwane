# Waxwane — Design

Date: 2026-12-05
Status: Draft for approval
Visual reference: `designs/waxwane-orbit.svg` ("Orbit")

## 1. Intent

Waxwane is a macOS menu bar app that shows, in one beautiful place, how much of each AI coding agent's usage limits you have used, when each limit resets, and which account is active, and that lets you switch Claude Code accounts.

It replaces the `rumps` menu bar UI that ships with claude-swap (`/Applications/claude-swap Menubar.app`, a plain NSMenu of text rows). It keeps all of claude-swap's account and auto-switch abilities, and it adds ChatGPT Codex usage alongside them. claude-swap stays the engine for everything Claude-account related. Waxwane is the UI and the glue.

Tagline (README): *AI usage waxes as you work and wanes when the window resets.*

## 2. Goals

1. **Menu bar readout:** usage numbers shown directly in the menu bar, with a moon-phase glyph.
2. **Orbit panel:** a click opens the panel from the design. It shows every agent and every account:
   - 5-hour and weekly usage, as used % or remaining %
   - absolute reset times and live countdowns
   - available reset credits and extra-usage credits
3. **Claude Code:** multiple accounts via claude-swap.
   - Manual switching: switch to a specific account, rotate to next, switch to best.
   - Auto-switch, with on/off and threshold controls.
   - Add, remove, alias and disable accounts.
4. **Codex:** multiple accounts, monitoring only (no switching).
   - The main account is the one Codex itself is signed into (`~/.codex`).
   - Additional accounts live in private Codex folders managed by Waxwane.
5. **claude-swap lifecycle:**
   - Detect whether claude-swap is installed.
   - Install it (one click when `uv` exists; step-by-step instructions otherwise).
   - Detect a newer release and run `cswap upgrade` when the user asks.
6. **Smooth replacement:** a smooth handover from claude-swap's own menu bar app, so there is one icon and one auto-switch engine.

## 3. Non-goals (v1)

- Switching Codex accounts.
- Redeeming reset credits from Waxwane. They are shown only; redeeming is left to the user in the agent's own UI.
- Agents other than Claude Code and Codex. The provider interface must make them addable later.
- Mac App Store distribution, sandboxing and notarized public releases.
- A switch-history view. claude-swap's log keeps it; this can come later.
- A light theme (see §12, decision D6).

## 4. Anti-goals (failures even if it "works")

- **Logging the user out of anything.** Waxwane must never refresh, copy or otherwise touch an OAuth token lineage that Claude Code, claude-swap or Codex owns. Both providers rotate refresh tokens on every refresh, so two holders of one lineage means one gets logged out.
- **Two auto-switch engines** running at once, or two claude-swap menu bar icons.
- **Hammering usage APIs.** Fetch pacing for Claude belongs to claude-swap; Codex polling must stay modest (§7.3).
- **Silently stale numbers.** If a reading is old or failing, the UI says so.
- **Depending on undocumented internals** of claude-swap or Codex where a versioned interface exists.

## 5. Constraints

- **Platform:** macOS 26 or later only. Swift 6 language mode with strict concurrency. SwiftUI.
- **Architecture and tests:** MVVM. Tests use Swift Testing (`import Testing`), not XCTest.
- **Bundle ID:** `app.pxfoundry.waxwane`. `LSUIElement = YES` (no Dock icon).
- **No App Sandbox.** Waxwane must run `cswap`, `uv` and `codex`, and read `~/.codex` and `~/.claude-swap-backup`. Hardened Runtime may stay on.
- **GUI processes don't inherit the login shell's `PATH`.** Executables are located explicitly (§7.5).
- **claude-swap is installed separately,** via `uv tool install`; Waxwane never bundles it. Current local version: 1.2.0.
- **Codex CLI** is required for Codex features. The local install is `~/.local/bin/codex` (0.173.0).
- **Repo:** `/Users/dallas/Code/personal/Waxwane` (GitHub remote, `main` branch).

## 6. Approaches considered

| # | Approach | Trade-off | Verdict |
|---|---|---|---|
| 1 | **Official tools as the backend:** `cswap … --json`, `cswap auto --json`, and `codex app-server` (JSON-RPC over stdio), each behind a provider protocol | Tokens stay with their owners; interfaces are versioned (claude-swap `schemaVersion: 1`, Codex publishes a JSON Schema). Costs one subprocess per Claude refresh (measured about 0.1 s) and depends on `codex app-server`, which is marked experimental. | **Chosen** |
| 2 | Call Anthropic and OpenAI usage endpoints directly with tokens read from the Keychain or `auth.json` | Fastest and dependency-free, but refreshing those tokens logs out Claude Code or Codex, and it reimplements claude-swap | Rejected (violates the first anti-goal) |
| 3 | Read the tools' files: claude-swap's `cache/usage.json` and Codex session rollouts (`~/.codex/sessions/**/rollout-*.jsonl`, `rate_limits` records) | Instant and offline, but internal formats; Codex data only updates while Codex is used; no reset credits; no extra accounts | **Fallback only** (§7.6) |

The user picked approach 1, with approach 3's speed for the first display.

## 7. How it works

### 7.1 Layout

```
Waxwane/
  Waxwane.xcodeproj
  Waxwane/                      app target: @main, MenuBarExtra, views, assets, Info.plist
  Packages/WaxwaneKit/          local Swift package: all logic, fully unit-tested
    Sources/WaxwaneKit/
      Models/                   Agent, Account, UsageWindow, ResetCredits, ExtraUsage, Snapshot
      Providers/                UsageProvider protocol, ClaudeSwapProvider, CodexProvider
      Services/                 ProcessRunner, ExecutableLocator, CodexAppServerClient,
                                AutoSwitchHost, ClaudeSwapInstaller, SnapshotCache, Settings
      ViewModels/               MenuBarViewModel, OrbitViewModel, AccountRowViewModel,
                                SettingsViewModel, AddAccountViewModel, ClaudeSwapStatusViewModel
    Tests/WaxwaneKitTests/      Swift Testing suites + JSON fixtures (redacted)
  designs/  docs/
```

- **Views** live in the app target. View models are `@MainActor @Observable` classes in WaxwaneKit, so they can be tested without the app.
- **Process and JSON-RPC access** go through protocols (`ProcessRunning`, `CodexRPC`), so tests use fakes.

### 7.2 Claude (via claude-swap)

**Reading**
- **Read usage** with `cswap list --json`. Shape (schema v1, verified):
  - Top level: `activeAccountNumber` and `accounts[]`.
  - Each account carries:
    - identity: `number`, `email`, `alias?`, `organizationName`, `active`, `disabled?`
    - usage: `usageStatus` (`ok`, `token_expired`, `api_key`, `keychain_unavailable`, `relogin_required`, `foreign_credential`, `no_credentials` or `unavailable`) and `usage.{fiveHour,sevenDay}.{pct,resetsAt,countdown,clock}`
    - optional extras: `usage.spend` (extra usage) and `usage.scoped[]` (per-model weekly limits)
    - metadata: `plan.label`, `loginExpiresAt`, `usageFetchedAt`, `usageAgeSeconds`
- **Decoding rules:** unknown fields are ignored. A `schemaVersion` other than 1 shows a "claude-swap version not supported" state instead of crashing.
- **Pacing:** claude-swap's own usage store paces the network, so calling `list --json` on Waxwane's refresh interval is safe.

**Actions** (each followed by a refresh)

| Action | Command |
|---|---|
| Switch to a specific account | `cswap switch <n> --json` |
| Rotate | `cswap switch --json` |
| Switch to best | `cswap switch --strategy best --json` |
| Next available | `cswap switch --strategy next-available --json` |
| Add the account currently logged into Claude Code | `cswap add` |
| Add from setup token | `cswap add-token -` (token on stdin, never on the command line) |
| Remove | `cswap remove <n>` (Waxwane confirms in its own UI; the builder verifies how to satisfy the CLI's own confirmation prompt non-interactively) |
| Alias | `cswap alias <n> <name>` / `--unset` |
| Disable / enable | `cswap disable <n>` / `cswap enable <n>` |

- **Errors:** a non-zero exit, or claude-swap's JSON error envelope `{error:{type,message}}`, is shown to the user.
- **The add flow** explains that claude-swap adds whichever account Claude Code is currently logged into. Step 1 is to log Claude Code into the new account (`/login`). Step 2 is the "Add" button.

**Auto-switch**
- Waxwane hosts `cswap auto --json` as a long-lived child process while auto-switch is enabled. It reads one JSON event per line (`schemaVersion`, `event`, `ts`, …).
- **Events acted on:**
  - `switch` (not `dryRun`): notification and refresh.
  - `account-quarantined`, `all-exhausted`, `config-warning`: notification.
  - `error`: notification, de-duplicated per message for 1 hour, as claude-swap's menu bar does.
  - Unknown events are ignored.
- **Restarts:** the child is restarted with backoff if it exits unexpectedly, and the panel's status line shows "Auto-switch stopped" with a restart action.
- **Settings:**
  - **On/off** is Waxwane's own setting.
  - **Threshold** (80/90/95/98%) reads and writes claude-swap's core config with `cswap config get|set autoswitch.threshold`, so the CLI and Waxwane agree. The running engine is restarted after a change.

### 7.3 Codex (via `codex app-server`)

**Homes**
- **Main account:** Codex's default home `~/.codex`, read through `codex app-server` with no `CODEX_HOME` override.
  - Waxwane never copies or symlinks its `auth.json`.
  - Any token refresh is done by Codex's own code with its own locking. This is the same process the user's Codex sessions use.
- **Additional accounts:** each gets a private home at `~/Library/Application Support/Waxwane/codex-homes/<uuid>/` (mode 0700). Waxwane always launches Codex with `CODEX_HOME=<that dir>`.
  - Adding an account runs `codex login` with that `CODEX_HOME`, which opens the browser for ChatGPT sign-in. The app-server `account/login/start` method is an acceptable alternative.
  - Verified: an empty `CODEX_HOME` reports "Not logged in".

**Duplicate guard**
- After login, read `account/read`. If the email (or account id) equals the main account's, or another added account's, discard that home and explain why: the same account in two places eventually logs one of them out.
- If the main `~/.codex` later becomes an account that also exists as an added account, flag the added one with "Signed in to Codex as this account, remove the extra copy".

**Protocol** (JSON-RPC 2.0, newline-delimited, verified against 0.173.0)
1. Request `initialize` with `{clientInfo:{name:"waxwane",version}}`, then send the notification `initialized`.
2. `account/read` returns `account.{email,planType,type,workspaceName}`.
3. `account/rateLimits/read` returns:
   - `rateLimits.primary` (5h: `usedPercent`, `windowDurationMins` 300, `resetsAt` in unix seconds)
   - `rateLimits.secondary` (weekly: 10080 min)
   - `planType`
   - `rateLimitResetCredits.{availableCount, credits[]{title,description,expiresAt,status}}`
   - `rateLimitsByLimitId`
   - Background polls pass `excludeResetCreditDetails: true`. A detailed read runs when the panel opens.
4. Codex labels windows by duration, not name: map the primary window to "5-hour" and the secondary to "Weekly" using `windowDurationMins`.

**Lifecycle**
- Spawn per poll versus keep a long-lived process per home (which also receives `account/rateLimits/updated` notifications): the builder's call.
- Spawn-per-poll was measured at about 0.45 s per read and is the simpler default.
- Long-lived processes must be capped and torn down on quit.

**Polling:** same interval setting as Claude (default 60 s). Never more than one in-flight request per home.

### 7.4 claude-swap install, update and replacement

**Detect.** Locate `cswap` (§7.5) and run `cswap --version`. States: *installed (version)*, *missing*, *broken* (present but fails to run).

**Install** (missing)
- If `uv` is found: offer "Install claude-swap", which runs `uv tool install claude-swap`. Waxwane doesn't need the `menubar` extra. Show the progress output.
- If `uv` is missing, show copyable steps and a "Check again" button:
  1. Install uv: `curl -LsSf https://astral.sh/uv/install.sh | sh`
  2. Install claude-swap: `uv tool install claude-swap`
- Waxwane does not run the uv install script itself.

**Update check**
- Once a day, and on demand from settings, fetch `https://pypi.org/pypi/claude-swap/json` → `info.version` and compare it with the installed version.
- When newer, show "Update available (x.y.z)" in settings and a subtle badge in the panel footer.
- "Update" runs `cswap upgrade` and shows its output, then re-checks the installed version.
- uv's release cooldown can make `upgrade` a no-op. If the version didn't change, say so using the command's own output; don't report success.

**Replacing claude-swap's menu bar app**
- On launch, run `cswap menubar --service-status`. If claude-swap's own menu bar service is installed or running, offer (once, dismissible, re-offered from settings) to "Turn off claude-swap's menu bar". That runs `cswap menubar --uninstall-service` after confirmation.
- Until that's done, Waxwane does not start its own auto-switch engine, and the status line explains why. This prevents two engines.
- On first launch, carry over the user's existing choices from `~/.claude-swap-backup/menubar_settings.json` (`auto_switch_enabled`, `refresh_interval`, `title_pct`), read-only.

### 7.5 Locating executables

Search in this order:
1. A user override in settings.
2. `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`.
3. Ask the login shell once: `/bin/zsh -lc 'command -v <name>'`.

- Cache the results, and re-resolve when an executable disappears.
- Child processes get a `PATH` that includes these directories, because `cswap` itself calls `uv` and `security`.

### 7.6 Instant first display and fallbacks

- On launch, render immediately from Waxwane's own last snapshot (`~/Library/Application Support/Waxwane/snapshot.json`, written after each successful refresh) and mark it with its age. Live data replaces it as it arrives.
- If `codex app-server` fails for the main account, fall back to the newest `rate_limits` record in `~/.codex/sessions/**/rollout-*.jsonl`. Label it with its age; it has no reset credits.
- Builder's note: preferring Waxwane's own cache over reading claude-swap's internal `usage.json` keeps the "instant" benefit of approach 3 without depending on that format.

### 7.7 Time handling

- Countdowns are computed live from absolute reset timestamps on a 60-second tick (`TimelineView`), never from the CLI's frozen `countdown` string.
- **A window whose reset time has passed** displays 0% used with "reset, refreshing…" until the next reading. A weekly window rolls forward by 7 days, as claude-swap's menu bar does.
- **Formats:**
  - Countdowns: `2h 14m`, `3d 6h`, `42m`.
  - Absolute times: "Today at 3:30 PM", "Tomorrow at 9:00 AM", or "Mon 9:00 AM", using the user's locale and 12/24-hour setting.

## 8. UI

Visual source of truth: `designs/waxwane-orbit.svg`. Its colours, sizes and hierarchy are the spec.

### 8.1 Menu bar item

**Content:** a moon-phase glyph whose lit fraction reflects the active Claude account's 5-hour usage (it waxes as you use it), followed by text.

| Mode | Example | Shows |
|---|---|---|
| **A (default)** | `◐ 38% used · 62% weekly` | Active Claude account |
| **B (setting)** | `✳ 38% · 62%   ◈ 29% · 48%` | One pair per agent: active Claude account and main Codex account |

- **Remaining display:** when the display mode is set to "Remaining", the numbers become remaining %, for example `62% left · 38% weekly left`.
- **Missing data:**
  - No Claude accounts: mode A falls back to the main Codex account.
  - No data at all: glyph only.
  - Attention states: a warning tint on the glyph, for example auto-switch stopped or a stale reading.
- **Implementation:** `MenuBarExtra` with `.menuBarExtraStyle(.window)`. The label is a small SwiftUI view: an image plus text.

### 8.2 Orbit panel

About 400 × 640 pt, with a dark palette taken from the SVG (background `#211F2A`, card `#302B3C`, accent `#C9AFF2`, primary text `#EDEBF4`, secondary text `#BCB4C7`). Top to bottom:

1. **Header:**
   - "WAXWANE" eyebrow (tracked caps).
   - "Your accounts" title.
   - ⚙ opens the Settings window.
   - Status line under the header when relevant, for example "Auto-switch running", "⚠ Auto-switch stopped — Restart" or "claude-swap not installed — Set up".
2. **Hero card (active Claude account):**
   - Agent glyph (✳), "Claude Code", then alias (or email name) · "Active".
   - 5-hour ring: % in the centre with "5h used" (or "5h left").
   - 5-hour reset: countdown and absolute time.
   - Weekly used: % with a bar, then "Resets in 3d 6h · Mon 9:00 AM".
   - When present:
     - a reset-credits chip ("1 reset available", with expiry on hover)
     - an extra-usage line (spend %)
     - per-model weekly limits
   - **"•••" menu:**
     - Rename alias
     - Disable/enable for auto-switch
     - Refresh credentials (`cswap add` for the current login)
     - Remove
     - Rotate / Switch to best / Next available
3. **Other accounts:** one row per remaining account, all Claude accounts first, then Codex.
   - Row contents:
     - glyph
     - "Claude · Work" or "Codex · Personal"
     - "5h 16% used · Weekly 33% used"
     - "Next reset in 1h 42m"
     - a reset-credits chip if any
     - a status note if not ok, for example "re-login needed"
   - **Switch › appears on Claude rows only.** Codex rows have no switch control (this deviates from the mock on purpose).
   - Disabled accounts are dimmed with a "Paused" tag.
   - "＋ Add" opens the Add Account window.
4. **Footer:**
   - "Updated just now" (age of the oldest live reading, with a stale warning).
   - "Display: Used ⌄" toggles Used/Remaining.
   - Badge when a claude-swap update is available.
   - Quit lives in the ⚙ menu or Settings.

- **Overflow:** the list scrolls when accounts exceed the panel height.
- **Empty state:** "Add your first account" with Claude and Codex options.

### 8.3 Windows outside the panel

A `MenuBarExtra` panel closes when focus leaves it, and logins open a browser. So these are standalone windows, opened from the panel, that activate the app:

- **Add Account:** choose Claude Code or Codex, then follow the guided steps.
  - Claude: log in → Add, or paste a setup token.
  - Codex: Sign in, which runs `codex login` in a new home, then the duplicate guard, then set a display name.
- **Settings:**
  - Menu bar mode (A/B)
  - Menu bar numbers: 5h / weekly / both (default both; carried over from claude-swap's `title_pct`)
  - Used/Remaining
  - Refresh interval: 30 s / 60 s / 5 min
  - Auto-switch on/off and threshold
  - Start at login (`SMAppService.mainApp`)
  - Notifications on/off
  - claude-swap section: version, install or update, "Turn off claude-swap's menu bar"
  - Codex accounts: rename, remove (deletes the private home)
  - Executable path overrides
  - Quit

### 8.4 Naming

- **Claude:** display name = claude-swap alias, else the part of the email before "@".
- **Codex:** display name = a name set in Waxwane (stored in Waxwane settings), else `workspaceName`, else the email name. The main Codex account defaults to "Main".

## 9. Data model (WaxwaneKit)

- `Agent`: `.claudeCode`, `.codex`.
- `UsageWindow`: `kind` (`.fiveHour`, `.weekly`, `.scoped(name)`), `usedPercent`, `resetsAt`.
- `ResetCredits`: `availableCount` and `credits[]` (`title`, `expiresAt`).
- `Account`:
  - identity: `id` (stable: `claude:<number>:<email>` / `codex:main` / `codex:<uuid>`), `agent`, `displayName`, `email`
  - state: `isActive`, `isDisabled`, `canSwitch`, `status` (ok or a typed problem)
  - usage: `windows`, `resetCredits?`, `extraUsage?`, `plan?`, `fetchedAt`
- `Snapshot`: `[Account]` + `takenAt`. It is `Codable`, so it can be cached to disk.
- `UsageProvider`: `func snapshot() async throws -> [Account]`. Claude also implements a `ClaudeAccountActions` protocol.

## 10. Testing (Swift Testing)

- **Decoding:** recorded, redacted fixtures of `cswap list --json`, `cswap switch --json`, the error envelope, `cswap auto --json` events, and Codex `account/read` and `account/rateLimits/read`. Cover every `usageStatus` value, missing optional fields, unknown fields and an unsupported `schemaVersion`.
- **Formatting:** countdowns, absolute-time phrasing, passed-reset roll-forward, Used/Remaining, menu bar modes A and B.
- **View models:** fed by fake providers. Cover the active/hero selection, row ordering, the Codex no-switch rule, stale and attention states, the duplicate guard, and installer state transitions.
- **Concurrency:** use a fake `ProcessRunning` and a scripted JSON-RPC peer for the `CodexAppServerClient` and the `AutoSwitchHost` restart/backoff logic.
- **No live network or real CLIs in unit tests.**

## 11. Left to the builder

- Spawn-per-poll versus long-lived `codex app-server` (§7.3).
- Exact ring, bar and spacing values beyond the SVG.
- SF Symbols versus custom glyphs for ✳ and ◈.
- Notification wording.
- Code-signing setup: local development signing with the user's team; notarization is out of scope.
- How to answer `cswap remove`'s confirmation non-interactively, verified against claude-swap 1.2.0.

## 12. Decisions made during design (for the user to check)

- **D1:** claude-swap's own menu bar is turned off by Waxwane (with confirmation) before Waxwane starts auto-switching; one engine only.
- **D2:** Waxwane never runs uv's installer script itself; it shows the steps.
- **D3:** Claude "reset credits" aren't exposed by claude-swap or by any documented API field. For Claude, v1 shows extra-usage credits when present, and reset credits once a usable field exists. Codex reset credits are shown from day one.
- **D4:** The instant first display comes from Waxwane's own snapshot cache rather than claude-swap's internal `usage.json`. Codex session logs are used only as a fallback.
- **D5:** Codex rows have no Switch control, unlike the mock.
- **D6:** v1 is dark-only, matching the Orbit palette, regardless of the system appearance.
- **D7:** Add Account and Settings are separate windows, because the panel closes when a browser login takes focus.
- **D8:** On first launch, Waxwane carries over claude-swap menu bar preferences (auto-switch on/off, refresh interval, which numbers show in the menu bar). Start at login defaults to on, as claude-swap's menu bar was.
