# Notarized Releases and App Updates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command builds a Developer ID–signed, notarized Waxwane DMG and publishes it as a GitHub release with a Sparkle appcast. Running copies find the release once a day, show a badge, and install it on request.

**Architecture:**
- WaxwaneKit gains an `AppUpdateStatus` observable model and a second footer badge, both unit-tested.
- The app target owns Sparkle (`SparkleUpdater`), bridging its gentle-reminder callbacks into that model.
- A bash `scripts/release.sh` drives `xcodebuild archive/-exportArchive`, `notarytool`, `stapler`, `hdiutil`, Sparkle's `sign_update` and `gh release create`.

**Tech Stack:** Swift 6, SwiftUI, XcodeGen, Sparkle 2.10.1 (SwiftPM), bash, `xcrun notarytool`, `gh`.

**Spec:** `docs/superpowers/specs/2026-12-05-releases-and-updates-design.md`

## Global Constraints

- Developer ID identity: "Developer ID Application", team `B22K597J7Z`. Notary keychain profile name: `waxwane-notary`.
- Sparkle `from: 2.10.1`, linked by the app target only. WaxwaneKit must not import Sparkle.
- `SUFeedURL` = `https://github.com/PxFoundry/Waxwane/releases/latest/download/appcast.xml`.
- `SUEnableAutomaticChecks` YES, `SUScheduledCheckInterval` 86400, `SUAllowsAutomaticUpdates` NO. Always ask before installing.
- Badge copy: "Waxwane Update Available". Settings copy: "Waxwane Update Available (x.y.z)". Debug note: "Updates are off in debug builds."
- Debug builds start the updater only when launched with `-WaxwaneEnableUpdates YES`. `-WaxwaneUpdateFeedURL <url>` overrides the feed in any build.
- DMG name: `Waxwane-<version>.dmg`. Tag: `v<version>`. Release title: `Waxwane <version>`.
- Enclosure URL: `https://github.com/PxFoundry/Waxwane/releases/download/v<version>/Waxwane-<version>.dmg`. `sparkle:minimumSystemVersion` 26.0.
- Build outputs go in `build/release/<version>/`, which is git-ignored via `build/`.
- No secrets in the repo. No AI attribution in commits.
- Nothing is pushed or published without the user's confirmation at the script's prompt.

## Review Focus

- **Dry run must not change git:** `release.sh --dry-run` leaves `git status` clean and creates no tag. Checked in Task 3, step 6.
- **First release with no earlier tag:** v0.1.0 gets build 1, and a version not higher than the latest tag is refused. Checked in Task 3, step 6, with `--dry-run 0.0.9`.
- **Badge buttons with nothing to install:** the Waxwane badge only renders with a version, and `checkForUpdates()` is a no-op while disabled. Tested in Task 1 (`checkIsIgnoredWhenDisabledOrBusy`).
- **Relaunch after an update:** the old copy shuts its engine down before the new one starts, and exactly one Waxwane and one `cswap auto` remain. Checked in Task 4, step 5.
- **Clicking the footer badge on a Debug build:** never opens Sparkle, because the status is disabled. Tested in Task 1 (`checkIsIgnoredWhenDisabledOrBusy`).

---

### Task 1: `AppUpdateStatus` and the Waxwane footer badge (WaxwaneKit)

**Files:**
- Create: `Packages/WaxwaneKit/Sources/WaxwaneKit/ViewModels/AppUpdateStatus.swift`
- Modify: `Packages/WaxwaneKit/Sources/WaxwaneKit/Presentation/FooterModel.swift`, `Packages/WaxwaneKit/Sources/WaxwaneKit/ViewModels/OrbitViewModel.swift`, `Packages/WaxwaneKit/Sources/WaxwaneKit/Testing/PreviewFixtures.swift` (pass the new closure)
- Test: `Packages/WaxwaneKit/Tests/WaxwaneKitTests/AppUpdateStatusTests.swift`, `OrbitPresentationTests.swift` (footer helper and badge test), and every `OrbitViewModel(` construction in the tests

**Interfaces:**
- Produces:
  ```swift
  @MainActor @Observable public final class AppUpdateStatus {
      public let isEnabled: Bool
      public var availableVersion: String?      // set by the updater bridge
      public var isBusy: Bool                   // set by the updater bridge: a check or install is under way
      public private(set) var automaticallyChecks: Bool
      public init(isEnabled: Bool, automaticallyChecks: Bool,
                  check: @escaping @MainActor () -> Void,
                  setAutomaticallyChecks: @escaping @MainActor (Bool) -> Void)
      public var canCheck: Bool                 // isEnabled && !isBusy
      public var badgeText: String?             // "Waxwane Update Available" when isEnabled and availableVersion != nil
      public var updateText: String?            // "Waxwane Update Available (x.y.z)" under the same condition
      public var disabledNote: String?          // "Updates are off in debug builds." when !isEnabled
      public func checkForUpdates()             // calls check() only when canCheck
      public func setAutomaticallyChecks(_ on: Bool)  // no-op when !isEnabled; else stores it and calls the closure
  }
  ```
  - `FooterModel` gains `public var appUpdateBadge: String?`.
  - `FooterModel.make(...)` gains the parameter `appUpdateBadge: String?`, placed after `updateAvailable:`, and copies it through.
  - `OrbitViewModel.init` gains `appUpdateBadge: @escaping @MainActor () -> String? = { nil }`, placed after `updateAvailable:`, and passes it to `FooterModel.make`.

- [ ] **Step 1: Write the failing tests** in `AppUpdateStatusTests.swift`:
  - `badgeAndTextFollowTheAvailableVersion`: with `availableVersion = nil`, `badgeText` and `updateText` are nil. Set it to `"0.2.0"`: `badgeText == "Waxwane Update Available"` and `updateText == "Waxwane Update Available (0.2.0)"`.
  - `disabledShowsTheNoteAndNoBadge`: with `isEnabled: false` and `availableVersion = "0.2.0"`: `badgeText == nil`, `disabledNote == "Updates are off in debug builds."`, `canCheck == false`.
  - `checkIsIgnoredWhenDisabledOrBusy`: a counting `check` closure is called 0 times when disabled, 0 times while `isBusy`, and 1 time when enabled and idle.
  - `automaticChecksToggle`: when enabled, `setAutomaticallyChecks(false)` stores false and calls the closure with false. When disabled, it neither stores nor calls.

  In `OrbitPresentationTests`, `footerShowsTheWaxwaneBadge`: `make(..., appUpdateBadge: "Waxwane Update Available")` gives `appUpdateBadge == "Waxwane Update Available"`, and passing nil gives nil.
- [ ] **Step 2: Run** `swift test --package-path Packages/WaxwaneKit --filter 'AppUpdateStatusTests|OrbitPresentationTests'`. Expected: the build fails because `AppUpdateStatus` isn't defined.
- [ ] **Step 3: Implement** `AppUpdateStatus` and the `FooterModel`/`OrbitViewModel` changes, and update every existing `FooterModel.make` / `OrbitViewModel(` call site (tests and `PreviewFixtures`) to compile.
- [ ] **Step 4: Run** the full `swift test --package-path Packages/WaxwaneKit`. Expected: all pass.
- [ ] **Step 5: Commit** "Add an app update status model and a Waxwane update badge to the footer".

### Task 2: Sparkle in the app, plus the footer and Settings UI

**Files:**
- Modify: `project.yml`. Add:
  - the package `Sparkle: {url: https://github.com/sparkle-project/Sparkle, from: 2.10.1}` and a `- package: Sparkle` dependency on the app target
  - `CURRENT_PROJECT_VERSION: 1`
  - `INFOPLIST_FILE: Waxwane/Info.plist`, keeping `GENERATE_INFOPLIST_FILE: YES` so the two plists merge
- Create: `Waxwane/Info.plist` with `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`, `SUScheduledCheckInterval` and `SUAllowsAutomaticUpdates`, using the values in Global Constraints.
- Create: `Waxwane/App/SparkleUpdater.swift`
- Modify: `Waxwane/App/AppEnvironment.swift` (own `SparkleUpdater` and expose `appUpdate: AppUpdateStatus`; pass `appUpdateBadge: { appUpdate.badgeText }` to `OrbitViewModel`), `Waxwane/App/WaxwaneApp.swift` (pass `appUpdate` to `SettingsView`; give `PanelFooter` its badge actions through `OrbitPanel`), `Waxwane/Views/PanelFooter.swift`, `Waxwane/Views/OrbitPanel.swift`, `Waxwane/Views/SettingsView.swift`

**Interfaces:**
- Consumes: `AppUpdateStatus` and `FooterModel.appUpdateBadge` from Task 1.
- Produces:
  - `final class SparkleUpdater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate` with `let status: AppUpdateStatus` and `init()`.
  - `PanelFooter(footer:, toggleDisplayMode:, installAppUpdate: () -> Void, openClaudeSwapSettings: () -> Void)`.
  - `OrbitPanel` gains `var installAppUpdate: () -> Void = {}`.
  - `SettingsView(model:, claudeSwap:, appUpdate: AppUpdateStatus)`.

- [ ] **Step 1: Generate Sparkle's key.**
  1. Run `xcodegen generate && xcodebuild -resolvePackageDependencies -project Waxwane.xcodeproj -scheme Waxwane`.
  2. Find `generate_keys` under the resolved artifacts, with `find ~/Library/Developer/Xcode/DerivedData/Waxwane-*/SourcePackages/artifacts -name generate_keys -type f`.
  3. Run it. It creates the EdDSA key in the login Keychain, or prints the existing one, and prints the public key.
  4. Put that public key in `Waxwane/Info.plist` as `SUPublicEDKey`.
- [ ] **Step 2: Implement `SparkleUpdater`:**
  - **Startup:** `isEnabled` is true in Release builds. In Debug it's true only when `UserDefaults.standard.bool(forKey: "WaxwaneEnableUpdates")`.
  - **Controller:** `SPUStandardUpdaterController(startingUpdater: isEnabled, updaterDelegate: self, userDriverDelegate: self)`.
  - **Status wiring:** `status.check` activates the app (`NSApp.activate()`) and then calls `controller.updater.checkForUpdates()`. `setAutomaticallyChecks` sets `updater.automaticallyChecksForUpdates`. `status.isBusy` follows `!updater.canCheckForUpdates`, observed with KVO.
  - **`feedURLString(for:)`:** returns `UserDefaults.standard.string(forKey: "WaxwaneUpdateFeedURL")`, or nil to use the Info.plist URL.
  - **`supportsGentleScheduledUpdateReminders`:** true.
  - **`standardUserDriverShouldHandleShowingScheduledUpdate(_:andInImmediateFocus:)`:** returns `immediateFocus`, so a check the user started shows Sparkle at once and a background one doesn't.
  - **`standardUserDriverWillHandleShowingUpdate(_:forUpdate:state:)`:** sets `status.availableVersion = update.displayVersionString` when `!state.userInitiated`.
  - **`standardUserDriverDidReceiveUserAttention(forUpdate:)`** and **`standardUserDriverWillFinishUpdateSession()`:** set `status.availableVersion = nil`.
- [ ] **Step 3: UI.**
  - **`PanelFooter`:** both badges become plain buttons with the existing capsule style, Waxwane first. The Waxwane badge calls `installAppUpdate`; the cswap badge calls `openClaudeSwapSettings`. Keep the `ViewThatFits` one-line/two-line fallback, with both badges together on the second line in an `HStack`.
  - **`SettingsView`:** a `Section("Waxwane")` placed before the `claude-swap` section, containing:
    - the version (`AboutFooterModel.versionText`)
    - when `updateText` is set, that text with an **Install** button calling `checkForUpdates()`
    - a **Check for Updates** button, disabled unless `canCheck`
    - a **Check for updates automatically** toggle bound to `automaticallyChecks` / `setAutomaticallyChecks`, disabled when `!isEnabled`
    - `disabledNote` in `Theme.textSecondary` when set
- [ ] **Step 4: Verify.**
  1. Run `xcodegen generate && xcodebuild -project Waxwane.xcodeproj -scheme Waxwane -destination 'platform=macOS' build`. Expected: BUILD SUCCEEDED with no warnings from Waxwane sources.
  2. Run `plutil -p <built app>/Contents/Info.plist`. It shows `SUFeedURL`, `SUPublicEDKey`, `CFBundleVersion` "1" and `CFBundleShortVersionString` "0.1.0".
  3. Run `swift test --package-path Packages/WaxwaneKit`, which must pass.
  4. Relaunch the Debug app (quit the old one first) and check exactly one Waxwane and one `cswap auto`.
  5. Render the footer with both badges using the scratch renderer (`scratchpad/panel-render`) and check it.
- [ ] **Step 5: Commit** "Check for Waxwane updates with Sparkle, with a footer badge and a Settings section".

### Task 3: Release script, export options and docs

**Files:**
- Create: `scripts/release.sh` (executable), `scripts/ExportOptions.plist`, `docs/releasing.md`
- Modify: `README.md` (Installing: download the latest release first; Updates → Waxwane rewritten; a short Releasing section linking `docs/releasing.md`)

**Interfaces:**
- **Usage:** `scripts/release.sh [--dry-run] [--notes-file <path>] <version>`.
- **Exit status:** non-zero with a one-line reason on any refusal.
- **`--dry-run`:** does everything up to and including the appcast in `build/release/<version>/`, signed with the Developer ID. It skips notarization, stapling, the git commit and tag, the push and the release.

- [ ] **Step 1: `ExportOptions.plist`:** `method` `developer-id`, `signingStyle` `manual`, `signingCertificate` `Developer ID Application`, `teamID` `B22K597J7Z`.
- [ ] **Step 2: `release.sh` preflight.**
  - **Arguments:** parse them. `<version>` must match `^[0-9]+\.[0-9]+\.[0-9]+$`.
  - **Git state:** the tree must be clean and on `main`. For a real run, `main` must also equal `origin/main` after `git fetch`.
  - **Version check:** take the latest tag with `git tag -l 'v*' --sort=-v:refname | head -1`. `<version>` must be newer than it (compare with `sort -V`); with no tag, any version is allowed.
  - **Build number:** the previous build plus 1, where the previous build is `CURRENT_PROJECT_VERSION` read from `git show <latestTag>:project.yml`. With no tag, it's 1.
  - **Tools:** `xcodegen`, `xcodebuild` and `gh auth status`. For a real run, also `xcrun notarytool history --keychain-profile waxwane-notary`.
  - **Sparkle's `sign_update`:** locate it under `build/release/SourcePackages/artifacts` after `xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath build/release/SourcePackages`.
- [ ] **Step 3: Build and sign.**
  1. Run `swift test --package-path Packages/WaxwaneKit`.
  2. Run `xcodegen generate`.
  3. Run `xcodebuild archive -project Waxwane.xcodeproj -scheme Waxwane -configuration Release -archivePath build/release/<v>/Waxwane.xcarchive -clonedSourcePackagesDirPath build/release/SourcePackages MARKETING_VERSION=<v> CURRENT_PROJECT_VERSION=<build> CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=B22K597J7Z CODE_SIGN_STYLE=Manual`.
  4. Run `xcodebuild -exportArchive -archivePath … -exportOptionsPlist scripts/ExportOptions.plist -exportPath build/release/<v>/export`.
  5. Check the signature with `codesign --verify --deep --strict --verbose=2`.
- [ ] **Step 4: Notarize, package and write the appcast.**
  1. **Real runs only:** `ditto -c -k --keepParent` the app, run `xcrun notarytool submit --keychain-profile waxwane-notary --wait`, then `xcrun stapler staple` the app.
  2. Stage the app and `ln -s /Applications` in a folder, then `hdiutil create -volname Waxwane -srcfolder <stage> -format UDZO build/release/<v>/Waxwane-<v>.dmg`.
  3. `codesign --sign "Developer ID Application" --timestamp` the DMG.
  4. **Real runs only:** notarize and staple the DMG, then run `spctl -a -vv -t exec` on the app, `spctl -a -t open --context context:primary-signature -vv` on the DMG, and `stapler validate` on both.
  5. Run `sign_update <dmg>`, which prints `sparkle:edSignature="…" length="…"`.
  6. Write `appcast.xml` with one `<item>`, using the fields in the spec's Release script step 8.
- [ ] **Step 5: Publish (real runs only).**
  1. Print a summary: version, build, DMG path and size, notarization IDs.
  2. Ask `Publish Waxwane <v> to GitHub? [y/N]`. Anything but `y` stops with outputs kept.
  3. On `y`: set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` with `sed`, commit "Release <v>", tag `v<v>`, and push `main` and the tag.
  4. Run `gh release create v<v> <dmg> <appcast> --title "Waxwane <v>"` with `--notes-file`, or `--generate-notes` when none is given.
  5. Print the release URL.
- [ ] **Step 6: Verify.**
  1. Run `shellcheck scripts/release.sh` (install it with `brew install shellcheck` if missing). It must report nothing.
  2. Run `scripts/release.sh --dry-run 0.1.0`. Expected:
     - The export, DMG and `appcast.xml` exist in `build/release/0.1.0/`.
     - `codesign -dv` on the app shows Authority "Developer ID Application: …" and flags `runtime`.
     - `appcast.xml` has `sparkle:version` 1, `shortVersionString` 0.1.0 and an `edSignature`.
     - `git status` is clean and `git tag` is unchanged.
  3. Run `scripts/release.sh --dry-run 0.0.9` after creating a temporary local tag `v0.1.0`. It must refuse because the version isn't newer. Delete the tag afterwards.
- [ ] **Step 7: Docs.**
  - **`docs/releasing.md`:**
    - **One-time setup:** `xcrun notarytool store-credentials waxwane-notary --apple-id <id> --team-id B22K597J7Z` with an app-specific password from appleid.apple.com; Sparkle `generate_keys` and the location of the public key; backing up with `generate_keys -x`.
    - **Making a release:** the dry run, then the real run.
    - **What the script checks.**
    - **Troubleshooting:** `notarytool log <id>`; an expired certificate; a lost Sparkle key.
  - **README:** the sections listed under Files.
- [ ] **Step 8: Commit** "Add a notarized release script and release docs".

### Task 4: Notarization setup and an end-to-end update test

**Files:** none committed, unless a fix is needed.

- [ ] **Step 1: Notarization login.** Collect the Apple ID and an app-specific password with `request_secret` (fields: Apple ID, not secret; app-specific password, secret; delivery file). Run `xcrun notarytool store-credentials waxwane-notary --apple-id "$(cat …)" --team-id B22K597J7Z --password "$(cat …)"`. Then run `xcrun notarytool history --keychain-profile waxwane-notary`, which must succeed.
- [ ] **Step 2: Older test build.** Run `scripts/release.sh --dry-run 0.1.0` (or reuse the Task 3 output). Quit the running Debug Waxwane and confirm its `cswap auto` exits. Copy `build/release/0.1.0/export/Waxwane.app` to `/Applications/Waxwane.app` and launch it.
- [ ] **Step 3: Newer test build.** Run `scripts/release.sh --dry-run 0.1.1`. Its `appcast.xml` points at the GitHub URL, so rewrite the enclosure URL in a copy to `http://localhost:8765/Waxwane-0.1.1.dmg`. Serve that folder with `python3 -m http.server 8765` in the background.
- [ ] **Step 4: Point the test install at it.** Quit `/Applications/Waxwane.app`, then relaunch it with `open -a /Applications/Waxwane.app --args -WaxwaneUpdateFeedURL http://localhost:8765/appcast.xml`. Then:
  1. Trigger **Check for Updates** in Settings, or wait for the badge, and click **Install**. The user may need to click in Sparkle's window: ask them to.
  2. Confirm Sparkle downloads, verifies, replaces and relaunches.
- [ ] **Step 5: Verify.**
  - `/Applications/Waxwane.app` reads version 0.1.1, build 2.
  - Exactly one Waxwane and one `cswap auto` are running, the auto-switch engine being a child of the new app.
- [ ] **Step 6: Clean up.**
  1. Stop the server and quit the test app.
  2. Remove `/Applications/Waxwane.app` unless the user wants to keep it.
  3. Remove `build/release/0.1.1`.
  4. Relaunch the Debug build, and check exactly one Waxwane and one `cswap auto`.

### Task 5: First release (v0.1.0)

- [ ] **Step 1:** Run `scripts/release.sh 0.1.0`. It notarizes for real.
- [ ] **Step 2:** At the publish prompt, show the user the summary and get their go-ahead before answering `y`.
- [ ] **Step 3:** Verify:
  - `gh release view v0.1.0` lists `Waxwane-0.1.0.dmg` and `appcast.xml`.
  - `curl -sL https://github.com/PxFoundry/Waxwane/releases/latest/download/appcast.xml` returns the appcast.
  - A downloaded DMG passes `spctl -a -t open --context context:primary-signature -vv`.
