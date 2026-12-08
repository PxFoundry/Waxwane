# Waxwane

*AI usage waxes as you work and wanes when the window resets.*

Waxwane is a macOS menu bar app that shows how much of your AI coding limits you've used, across every account you have, in one place. It covers **Claude Code** and **OpenAI Codex**. It shows your 5-hour and weekly usage, when each limit resets, and which account is active. It switches Codex accounts manually and Claude Code accounts manually or automatically using [claude-swap](https://github.com/realiti4/claude-swap).

![The Orbit panel design](designs/waxwane-orbit.svg)

<sub>The Orbit design reference.</sub>

## Contents

- [What it does](#what-it-does)
- [Requirements](#requirements)
- [Installing](#installing)
- [How it works](#how-it-works)
- [claude-swap](#claude-swap)
- [Adding accounts](#adding-accounts)
- [The menu bar and the Orbit panel](#the-menu-bar-and-the-orbit-panel)
- [Settings](#settings)
- [Notifications](#notifications)
- [Updates](#updates)
- [Privacy and safety](#privacy-and-safety)
- [Files Waxwane keeps](#files-waxwane-keeps)
- [Development](#development)
- [Troubleshooting](#troubleshooting)
- [Uninstalling](#uninstalling)
- [License](#license)

## What it does

- **Usage in the menu bar.** A moon glyph fills in as your 5-hour usage climbs. Next to it are the numbers, for example `38% used · 62% weekly`.
- **The Orbit panel.** Click the menu bar item to open the panel. It shows every account for both agents:
  - 5-hour and weekly usage, as percent used or percent remaining
  - live countdowns and the actual reset times ("Resets in 3d 6h · Mon 9:00 AM")
  - Codex reset credits, Claude extra usage, and Claude per-model weekly limits when your plan has them
- **Claude Code account switching.** Switch to a specific account, rotate to the next one, or pick the best one available. Turn on auto-switch and claude-swap moves you to another account when the active one passes your threshold.
- **Codex account switching.** Monitor and manually switch between your main Codex sign-in and extra ChatGPT accounts.
- **claude-swap management.** Waxwane detects claude-swap, installs it, tells you when an update is out, and upgrades it when you ask.
- **Honest numbers.** Waxwane shows the last known values the moment it launches, labelled with their age, then replaces them as live readings arrive. Old or failing readings are marked; they never pass for fresh ones.

## Requirements

| | |
|---|---|
| macOS | 26 or later |
| To build | Xcode 26 (Swift 6) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) |
| Claude Code features | [claude-swap](https://github.com/realiti4/claude-swap). Waxwane can install it for you if [uv](https://docs.astral.sh/uv/) is installed. |
| Codex features | The [Codex CLI](https://github.com/openai/codex) (`codex`) |

You need only the tools for the agents you use. With no Codex CLI, Waxwane shows Claude only, and the other way round.

## Installing

### Download

1. Download `Waxwane-<version>.dmg` from the [latest release](https://github.com/PxFoundry/Waxwane/releases/latest).
2. Open it and drag **Waxwane** into **Applications**.
3. Open Waxwane from Applications.

Releases are signed with a Developer ID and notarized by Apple, so they open without Gatekeeper warnings. After that, Waxwane keeps itself up to date. See [Updates](#updates).

### Build from source

```sh
brew install xcodegen
git clone git@github.com:PxFoundry/Waxwane.git
cd Waxwane
xcodegen generate
xcodebuild -project Waxwane.xcodeproj -scheme Waxwane -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build build
```

Then copy the app into `/Applications` and open it:

```sh
ditto build/Build/Products/Release/Waxwane.app /Applications/Waxwane.app
open /Applications/Waxwane.app
```

A build from source is signed ad hoc and isn't notarized. That's fine for an app you build yourself on your own Mac, and it still updates itself through Sparkle once installed.

Waxwane has no Dock icon. Look for the moon in the menu bar.

**First launch:**
- If you used claude-swap's own menu bar app, Waxwane carries over your choices from it: auto-switch on or off, refresh interval, and which numbers show in the menu bar. It only reads that file, never changes it.
- Waxwane registers itself to start at login. You can turn that off in Settings.
- If claude-swap's own menu bar app is still installed, Waxwane offers to turn it off. See [Taking over from claude-swap's menu bar](#taking-over-from-claude-swaps-menu-bar).

## How it works

Waxwane is the interface. It doesn't talk to Anthropic or OpenAI directly. The agents' own tooling reads usage; Waxwane exchanges local Codex credentials when you switch accounts:

```
            ┌─────────── Waxwane (menu bar + Orbit panel) ───────────┐
            │                                                        │
   cswap list/switch/add --json                       codex app-server (JSON-RPC)
   cswap auto --json (auto-switch)                    one per Codex home
            │                                                        │
       claude-swap  ──►  Claude Code accounts       ~/.codex (active sign-in)
                                                    Waxwane's private Codex homes
```

### Claude Code

Everything to do with Claude accounts goes through claude-swap's command line:

- **Usage:** `cswap list --json` (schema version 1). claude-swap paces its own requests to Anthropic, so Waxwane can ask on every refresh.
- **Actions:** switch, rotate, switch to best, next available, add, add from a setup token, remove, rename, disable and enable. Each one maps to a `cswap` command, and the panel refreshes after it.
- **Auto-switch:** while auto-switch is on, Waxwane runs `cswap auto --json` as a child process and reads its events. If the engine exits unexpectedly, Waxwane restarts it with backoff. If it keeps failing, the panel shows "Auto-switch stopped" with a Restart button. Waxwane makes sure only one engine ever runs: it cleans up an engine left behind by a crash, stops the engine when you quit, and refuses to run a second copy of itself.

Claude doesn't publish reset credits anywhere claude-swap can read them, so for Claude accounts Waxwane shows extra-usage spend instead.

### Codex

Codex usage comes from `codex app-server`, Codex's own JSON-RPC interface (`account/read` and `account/rateLimits/read`). Waxwane uses it two ways:

- **Your main account** is the account Codex is signed into in `~/.codex`. Codex handles refreshing its login.
- **Extra accounts** each get a private Codex home inside Waxwane's folder. Waxwane runs Codex with `CODEX_HOME` set to that home to read their usage.

The 5-hour and weekly windows are matched by their duration, and available reset credits are shown with their expiry. Background refreshes skip the credit details to stay light. A full read happens whenever you open the panel.

If `codex app-server` fails for the main account, Waxwane falls back to the newest usage record in Codex's session logs (`~/.codex/sessions`). That reading is labelled as coming from the session log, along with its age.

To switch, quit Codex and close all Codex terminal and editor sessions, click **Switch** on the account, then reopen Codex after the switch finishes. Waxwane cannot stop an already-running client from refreshing a login during the switch; that can sign the account out. Waxwane exchanges the ChatGPT credentials in the active and selected private homes, along with the account labels. It supports file-based credentials and direct macOS Keychain entries. New accounts use Keychain storage when the main account is Keychain-only. A switch is refused if it would move a Keychain-only credential into a file-backed home; for an existing file-backed extra, remove and add it again to sign it in to a new Keychain-backed home. It pauses its own Codex reads, takes Codex authentication locks, and verifies the accounts before and after switching. Codex's background app-server daemon keeps the sign-in it started with, so after a switch Waxwane restarts it if it's running (`codex app-server daemon restart`); work running through the daemon is interrupted. Apps that run their own Codex server, such as T3 Code, keep the previous sign-in too, and Waxwane can't restart them, so it refuses to switch while one is running and names the app; close its Codex threads first. macOS may ask you to allow Keychain access. If a home has conflicting file and Keychain copies, Waxwane stops rather than guessing which is current. Codex’s separate encrypted-secrets and ephemeral backends are not supported. An interrupted switch can be recovered in Settings → Codex accounts after closing all Codex sessions; a running session can also sign an account out during recovery, so reopen Codex only after recovery finishes. Recovery keeps a sign-in that Codex refreshed for one of the two accounts, but stops if either home now holds a different account. If recovery can't finish, **Discard recovery data…** keeps the credentials as they are, sets the account names to match them, and deletes Waxwane's copy from before the switch.

## claude-swap

[claude-swap](https://github.com/realiti4/claude-swap) (`cswap`) is a multi-account switcher for Claude Code, by [@realiti4](https://github.com/realiti4). It's the engine behind every Claude feature in Waxwane. It's installed separately and stays its own tool, so `cswap` in your terminal and Waxwane always agree.

### Installing it from Waxwane

If claude-swap is missing, the panel shows "claude-swap isn't installed" with a way to set it up.

- **uv is installed:** click **Install claude-swap**. Waxwane runs `uv tool install claude-swap` and shows the output as it goes.
- **No uv:** Waxwane shows the two commands to run in Terminal, each with a copy button, then a **Check again** button:

  ```sh
  curl -LsSf https://astral.sh/uv/install.sh | sh
  uv tool install claude-swap
  ```

Waxwane never runs uv's install script itself.

### Taking over from claude-swap's menu bar

claude-swap comes with its own menu bar app, which runs its own auto-switch engine. Two engines switching the same accounts would fight each other. So while claude-swap's menu bar is installed, Waxwane keeps its own auto-switch off and the status line says why.

Waxwane offers to **Turn off claude-swap's menu bar**. That runs `cswap menubar --uninstall-service` after you confirm. You can dismiss the offer and find it again later in Settings → claude-swap. This removes only the menu bar service; your claude-swap accounts and settings stay as they are.

### Auto-switch threshold

The threshold (80, 90, 95 or 98%) is claude-swap's own setting. Waxwane reads and writes it with `cswap config get|set autoswitch.threshold`, so the CLI and the app always agree. Changing it restarts the running engine so the new value applies straight away.

## Adding accounts

Click **＋ Add** in the panel, or **Add your first account** when the panel is empty. Pick **Claude** or **Codex**.

### Claude Code

claude-swap adds whichever account Claude Code is signed into at the moment:

1. In Claude Code, run `/login` and sign in to the account you want to add.
2. Back in Waxwane, click **Add**.

Repeat for each account. Or choose **Use a setup token instead** and paste a long-lived token from `claude setup-token`; the email field is optional. Waxwane passes the token to `cswap add-token` on standard input, never on the command line.

To manage an account, use the **•••** menu on the active account's card: Rename Alias…, disable or enable it for auto-switch, Refresh Credentials, Remove…, plus Rotate, Switch to Best and Next Available. Other Claude accounts have a **Switch ›** button on their row.

### Codex

1. Click **Sign in with ChatGPT**. Waxwane creates a new private Codex home and runs `codex login` in it, which opens your browser.
2. Sign in to the ChatGPT account you want to add.
3. Give it a display name if you like, then save.

Waxwane won't add the same account twice. If you sign in as your main Codex account, or one you've already added, it discards the new home and explains why: the same login in two places ends up signing one of them out. If your main `~/.codex` later becomes an account you also added, that row asks you to remove the extra copy.

Rename or remove inactive Codex accounts in Settings → Codex accounts. Removing one deletes its private home. Your main `~/.codex` is never removed.

## The menu bar and the Orbit panel

### Menu bar

| Mode | Example | Shows |
|---|---|---|
| **Active Claude account** (default) | `◐ 38% used · 62% weekly` | The active Claude account |
| **One per agent** | `✳ 38% · 62%   ◈ 29% · 48%` | The active Claude account and your main Codex account |

- Choose 5-hour, weekly, or both numbers.
- Switch between used and remaining, for example `62% left · 38% weekly left`.
- With no Claude accounts, the default mode shows your main Codex account. With no data at all, only the moon shows.
- The moon gets a warning tint when something needs attention, such as auto-switch stopping or a reading going stale.

### Orbit panel

- **Header:** the title, a status line when something needs you (auto-switch stopped, claude-swap missing, the old menu bar still installed, and so on), and **⚙** for Settings and Quit.
- **Hero card:** the active Claude account with its 5-hour ring, weekly bar, reset times, credits and extra usage, and the **•••** actions menu.
- **Other accounts:** every other Claude account first, then your Codex accounts. Disabled accounts are dimmed and tagged **Paused**. Accounts with a problem, such as a login that needs renewing, say so on their row. The panel grows to fit up to three other accounts. With more, the list scrolls, and the count next to "Other accounts" shows how many there are.
- **Footer:** how long ago the oldest live reading arrived ("Updated 2m ago", or "· stale" when it's too old), the Used/Remaining toggle, and update badges. **Waxwane Update Available** installs a new Waxwane release; **cswap Update Available** opens Settings for a new claude-swap release.

Countdowns tick live from the actual reset times. When a window's reset time passes, it shows 0% with "reset, refreshing…" until the next reading arrives.

The panel uses a dark palette taken from the Orbit design, whatever your system appearance. The menu bar glyph adapts to light and dark menu bars.

## Settings

Open Settings from **⚙** in the panel.

| Section | Options |
|---|---|
| **Menu bar** | Mode (active Claude account, or one per agent) and numbers (5-hour, weekly or both) |
| **General** | Display (used or remaining), Start at login, Notifications |
| **Refresh** | Refresh every 30 seconds, 60 seconds (default) or 5 minutes |
| **Auto-switch** | Switch accounts automatically, and the threshold |
| **Waxwane** | Version, **Install** when an update is out, **Check for Updates**, Check for updates automatically |
| **claude-swap** | Installed version, **Check for updates**, **Update to x.y.z**, install, **Turn off claude-swap's menu bar** |
| **Codex accounts** | Rename or remove extra Codex accounts |
| **Advanced** | Custom paths for `cswap`, `uv` and `codex` |
| | **Quit Waxwane** |

**Finding tools.** Apps started from Finder don't get your shell's `PATH`, so Waxwane looks for `cswap`, `uv` and `codex` itself, in this order:
1. Your custom path in Settings → Advanced.
2. `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.
3. Your login shell's `command -v`.

The tools Waxwane runs get a `PATH` that includes these folders, because claude-swap itself calls `uv` and `security`.

**Start at login** uses macOS's login items. If macOS wants your approval, Settings says so and shows an **Open Login Items** button that takes you to System Settings → General → Login Items.

## Notifications

Waxwane posts a notification when an account reaches a limit or the auto-switch engine reports something:

| Notification | When |
|---|---|
| **Auto-switched account** | claude-swap moved you to another account |
| **Account quarantined** | claude-swap set an account aside, with the reason |
| **All accounts exhausted** | Every account hit its limit, with the earliest reset time when known |
| **Configuration warning** | claude-swap found a problem in its configuration |
| **Auto-switch error** | The engine reported an error. Each distinct message shows at most once an hour. |
| **Codex limit reached** / **Claude limit reached** | An account used all of its 5-hour or weekly limit, with when it resets |
| **Codex limit reset** / **Claude limit reset** | A limit Waxwane told you about has reset, so the account is ready again |

Limit notifications cover every Codex account. For Claude accounts they're only sent while auto-switch isn't running, since claude-swap's engine already tells you when it switches away from an account or every account is used up. Each limit is announced once per limit period, even across restarts. Disabled accounts are left out.

macOS asks for permission the first time Waxwane has something to tell you, not at launch. To turn them off, use the Notifications toggle in Settings, or System Settings → Notifications → Waxwane.

## Updates

### claude-swap

Waxwane checks for a new claude-swap release **once a day**. It also checks when you click **Check for updates** in Settings. The check compares the installed version (`cswap --version`) with the latest version on PyPI (`https://pypi.org/pypi/claude-swap/json`).

When a newer version is out, Settings shows **cswap Update Available (x.y.z)** with an **Update to x.y.z** button, and the panel footer shows a **cswap Update Available** badge. The "cswap" makes it clear the update is for claude-swap, not Waxwane. Waxwane never upgrades on its own. Clicking Update runs `cswap upgrade`, then checks the installed version again:

- If the version changed, it says so and restarts the auto-switch engine (if it's running) on the new version.
- If nothing changed, it says that too, using the command's own output. uv's release cooldown sometimes delays a brand-new release by a while.

### Waxwane

Waxwane updates itself with [Sparkle](https://sparkle-project.org), the standard Mac updater:

- **Once a day** it reads the update list (`appcast.xml`) attached to the [latest GitHub release](https://github.com/PxFoundry/Waxwane/releases/latest). You can turn that off in Settings → Waxwane.
- **When a newer version is out**, it doesn't interrupt you. The panel footer shows **Waxwane Update Available**, and Settings → Waxwane shows the version with an **Install** button.
- **It always asks first.** Clicking the badge or **Install** opens Sparkle's window with the release notes. **Install Update** downloads the new version, checks that it was signed with Waxwane's release key, quits Waxwane (which stops its auto-switch engine), replaces the app and relaunches it.
- **Check now** with Settings → Waxwane → **Check for Updates**.

Your settings and Codex accounts live outside the app bundle, so they carry over. Debug builds don't check for updates; see [Building](#building).

## Privacy and safety

- **Credential handling.** Claude Code and claude-swap manage their own credentials. For Codex switching, Waxwane exchanges credentials stored in files or direct Keychain entries; credential files are written with mode 0600. Recovery records containing Keychain credentials stay in the Keychain. Codex itself refreshes its tokens. Close running Codex clients before switching so they do not refresh a credential during the exchange.
- **Your folders.** Switching can change `~/.codex/auth.json` and creates or uses `~/.codex/auth.lock` to coordinate credential writes. Waxwane does not change `~/.claude*` or `~/.claude-swap-backup`. On first launch it reads claude-swap's menu bar settings from `~/.claude-swap-backup/menubar_settings.json`.
- **Two network calls of its own:** the daily claude-swap version check on PyPI, and the daily Waxwane update check on GitHub (plus the download when you install an update). claude-swap and Codex make their own requests to Anthropic and OpenAI, the same as when you use them in a terminal.
- **Updates are signed.** Sparkle installs an update only when it's signed with Waxwane's release key, whose public half is built into the app.
- **No sandbox.** Waxwane has to run `cswap`, `uv` and `codex` and read `~/.codex`, which the App Sandbox doesn't allow. The Hardened Runtime stays on.
- **Setup tokens** go to claude-swap on standard input, so they never appear in process listings.

## Files Waxwane keeps

Everything is in `~/Library/Application Support/Waxwane/`:

| File | What it is |
|---|---|
| `settings.json` | Your settings |
| `snapshot.json` | The last readings, shown immediately at the next launch |
| `codex-accounts.json` | Your extra Codex accounts and their display names |
| `codex-homes/<id>/` | Each extra Codex account's private home (folder mode 0700) |
| `codex-pending.json` | Tracks Codex sign-ins that are still in progress, so one interrupted partway is cleaned up later |
| `codex-homes/<id>/switch-journal.json` | Recovery data for an interrupted file switch, or a reference to a Keychain recovery record for a Keychain switch |
| `cswap-auto.pid` | The running auto-switch engine, so an engine left behind by a crash is stopped at the next launch |
| `instance.lock` | Makes sure only one copy of Waxwane runs at a time |

Settings files are written atomically. If `codex-accounts.json` ever can't be read, Waxwane moves it aside as `codex-accounts.json.corrupt-…`. It doesn't start over with an empty list, and it won't clean up any Codex homes until the problem is sorted out.

## Development

### Project layout

```
Waxwane/
  project.yml                 XcodeGen spec (the .xcodeproj is generated and git-ignored)
  Waxwane/                    App target: SwiftUI views, app wiring, assets
    App/                      Startup, notifications, login item
    Views/                    Orbit panel, cards, rows, Settings, Add Account
  Packages/WaxwaneKit/        Local Swift package with all the logic, fully unit-tested
    Sources/WaxwaneKit/
      Models/                 Account, Agent, UsageWindow, Snapshot
      Claude/                 claude-swap CLI client and account actions
      Codex/                  app-server client, provider, private homes, enrolment
      AutoSwitch/             cswap auto host, pidfile, orphan cleanup
      ClaudeSwapManagement/   install, update check, legacy menu bar detection
      Coordination/           UsageCoordinator: refresh scheduling and the snapshot cache
      Presentation/           Pure models for the menu bar, cards, rows and footer
      ViewModels/             @MainActor @Observable view models
      Process/                Process runner, executable lookup, single-instance lock
      Settings/               Settings store, atomic JSON files, carry-over from claude-swap
    Tests/WaxwaneKitTests/    Swift Testing suites with redacted fixtures
  designs/waxwane-orbit.svg   Visual reference
  docs/                       Design spec and implementation plan
```

The architecture is MVVM. View models live in WaxwaneKit, so they can be tested without the app. Every process and JSON-RPC call goes through a protocol, so the tests use fakes and never run the real `cswap` or `codex`. The code uses Swift 6 language mode with strict concurrency.

### Setup

```sh
brew install xcodegen
xcodegen generate        # run again after adding or removing files, or editing project.yml
open Waxwane.xcodeproj
```

### Building

**Debug** builds for day-to-day work:

```sh
xcodegen generate
xcodebuild -project Waxwane.xcodeproj -scheme Waxwane -configuration Debug \
  -destination 'platform=macOS' build
```

Or press ⌘R in Xcode. A Debug build behaves like a Release build with one exception: **it doesn't register itself as a login item.** Otherwise a throwaway DerivedData build would end up starting every time you log in. To test Start at login in a Debug build, pass a launch argument, either in the Xcode scheme (Run → Arguments) or from the command line:

```sh
open path/to/Debug/Waxwane.app --args -WaxwaneEnableLoginItem YES
```

**Release** builds for installing:

```sh
xcodegen generate
xcodebuild -project Waxwane.xcodeproj -scheme Waxwane -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build build
# → build/Build/Products/Release/Waxwane.app
```

Both configurations are signed ad hoc (`CODE_SIGN_IDENTITY = "-"`). Published releases are signed with the Developer ID and notarized by `scripts/release.sh`; see [Releasing](#releasing).

**Debug builds don't check for updates**, so one never offers to replace itself with the release. To try the updater in a Debug build, launch it with `-WaxwaneEnableUpdates YES`.

**Only one copy runs at a time.** If you launch a build while another copy of Waxwane is running, including the one in `/Applications`, the new one brings the running copy forward and quits. Quit the running copy first when you want to try a new build.

### Testing

The tests use Swift Testing and live in the WaxwaneKit package:

```sh
swift test --package-path Packages/WaxwaneKit
```

To run one suite or test:

```sh
swift test --package-path Packages/WaxwaneKit --filter UsageCoordinatorTests
```

What the tests cover:
- **Decoding:** recorded, redacted output from `cswap list/switch/auto --json`, claude-swap's error envelope, and Codex `account/read` and `account/rateLimits/read`, including unknown fields, missing fields and unsupported schema versions.
- **Formatting:** countdowns, reset-time phrasing, used and remaining, and both menu bar modes.
- **View models and presentation:** run against fake providers.
- **Process and concurrency:** the auto-switch host's restart and backoff, process-group cleanup, the Codex JSON-RPC client against a scripted peer, the single-instance lock, and atomic settings writes.

Unit tests never touch the network or the real CLIs. The `swift test` command above is the one to rely on; running the tests from Xcode with ⌘U isn't guaranteed to work.

### Releasing

`scripts/release.sh <version>` builds the Release app, signs it with the Developer ID, notarizes and staples it, and packages a DMG. It then signs the update for Sparkle, writes `appcast.xml`, and, after asking, tags the release and publishes it on GitHub. `--dry-run` does everything except notarizing and publishing. The one-time setup (notarization login, Sparkle signing key and its backup) and a local update test are in [docs/releasing.md](docs/releasing.md).

### Cleaning up

`scripts/cleanup.sh` deletes everything the project regenerates on its own and lists each item with its size, then the total freed. That covers `build/`, WaxwaneKit's `.build`, the generated `Waxwane.xcodeproj`, `.DS_Store` and `.xcuserstate` files, and this project's DerivedData. Run `xcodegen generate` afterwards to get the Xcode project back.

```sh
scripts/cleanup.sh --dry-run   # list what would go, with sizes
scripts/cleanup.sh
```

Release builds in `build/release/<version>/` are kept. Each holds the archive with that build's debug symbols, which a rebuild can't reproduce; pass `--releases` to remove them too. `--keep-project`, `--no-derived-data` and `--superpowers` adjust the rest; `--help` lists them. The script leaves build output alone while a build or release is running, the Xcode project alone while Xcode is open, and DerivedData alone while a Waxwane built there is running.

### Logs

Waxwane logs through the unified logging system under the subsystem `app.pxfoundry.waxwane`:

```sh
log stream --predicate 'subsystem == "app.pxfoundry.waxwane"'
```

## Troubleshooting

**"claude-swap isn't installed" when it is.** Waxwane couldn't find `cswap`. Run `command -v cswap` in Terminal and paste the result into Settings → Advanced → cswap path.

**Auto-switch stays off.**
- Check the status line. If claude-swap's own menu bar is still installed, turn it off from the status line or from Settings → claude-swap.
- If it says "Auto-switch stopped", click **Restart**.

**"Checking claude-swap…" stays on screen.** Auto-switch waits until Waxwane knows whether claude-swap's own menu bar is installed, so two engines never run at once. Waxwane reads that from launchd and claude-swap's plist files, which normally takes a moment. It doesn't use `cswap menubar --service-status`, because that runs `sfltool` and asks for an administrator password every time. If the check can't get an answer, auto-switch stays blocked to be safe. Open Settings to try again.

**A Codex account says "from Codex session log".** `codex app-server` couldn't be reached for that account, so the numbers come from Codex's session logs and won't include reset credits. Check that `codex` runs in Terminal, and set its path in Settings → Advanced if needed.

**Numbers say "stale".** The last successful reading is old. Usually a CLI is failing; open the panel to see each account's status note.

**Start at login doesn't stick.** Open Settings and follow the **Open Login Items** prompt to approve Waxwane in System Settings.

## Uninstalling

1. In Settings, turn off **Start at login**, then click **Quit Waxwane**. Quitting also stops its auto-switch engine.
2. Delete `/Applications/Waxwane.app`.
3. Optionally, delete `~/Library/Application Support/Waxwane/`. This **signs out your extra Codex accounts**, because their private homes live there. Your main `~/.codex`, Claude Code and claude-swap aren't affected.

claude-swap stays installed and keeps all its accounts. To remove it too, run `uv tool uninstall claude-swap`.

## License

MIT. See [LICENSE](LICENSE).

claude-swap is a separate project with its own MIT license: <https://github.com/realiti4/claude-swap>.
