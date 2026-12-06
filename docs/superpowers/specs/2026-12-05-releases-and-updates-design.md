# Waxwane — Notarized releases and app updates

Date: 2026-12-05
Status: Approved ("ask. go")

## Intent

Ship Waxwane the way a real Mac app ships. A release is signed with the Developer ID, notarized by Apple and published on GitHub, so it opens on any Mac without Gatekeeper warnings. A running Waxwane finds newer releases by itself and installs them in one click.

Waxwane runs all day in the menu bar, so an update that means quitting it and dragging in a new copy tends never to happen. The update path has to be close to free.

## Goals

1. **One command makes a release:** `scripts/release.sh <version>` bumps the version, builds, signs, notarizes, packages, signs the update, tags, and publishes a GitHub release. It asks for confirmation before anything goes public.
2. **Notarized and stapled:** both the app and the DMG pass `spctl` and `stapler validate`.
3. **Updates through Sparkle 2:**
   - Waxwane checks once a day.
   - When an update is found, it shows a **Waxwane Update Available** badge in the panel footer and an update row in Settings.
   - It always **asks before installing** (user decision).
   - Installing downloads the update, verifies its EdDSA signature, quits Waxwane, replaces it and relaunches.
4. **Settings gets a Waxwane section:** the version, **Check for Updates**, and a **Check for updates automatically** toggle.

## Non-goals

- CI release builds (GitHub Actions). The certificate and keys stay in the user's Keychain.
- Delta updates, beta or prerelease channels, and in-app release notes styling beyond Sparkle's window.
- A Mac App Store build.
- Installing updates without asking.

## Anti-goals

- **An update that can't be verified.** Every update is EdDSA-signed, and the public key ships in the app.
- **Interrupting work.** No silent install, and no relaunch mid-session without the user's click.
- **Leaving the auto-switch engine running across an update.** Quitting for the install goes through the normal `willTerminate` shutdown, so `cswap auto` stops. The single-instance lock lets the relaunched copy start.
- **A debug build offering to replace itself** with the release, or registering an update check against DerivedData builds.
- **Committing secrets.** The notarization credentials and Sparkle's private key never enter the repo.

## Constraints

- **Signing:** Developer ID Application certificate for team `B22K597J7Z`, already in the login Keychain. The Hardened Runtime is already on. No App Sandbox, so Sparkle's XPC services aren't needed.
- **Repo:** `PxFoundry/Waxwane` on GitHub is public, so release assets download without a token.
- **Version keys:** Sparkle compares `CFBundleVersion`, so every release needs a higher build number. Today `MARKETING_VERSION` is 0.1.0 and there is no `CURRENT_PROJECT_VERSION`.
- **Existing patterns:** Debug builds already gate a side effect behind a launch argument (`-WaxwaneEnableLoginItem YES`). The update gate follows the same pattern.
- **Project shape:** XcodeGen generates the project from `project.yml`. Logic lives in WaxwaneKit with Swift Testing tests. Views live in the app target.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| A | Check GitHub's latest release once a day, show a badge, and open the release page | Small, with no dependency. The user still downloads and replaces the app by hand. |
| **B** | **Sparkle 2: a signed appcast, with one-click download, verify, install and relaunch** | **Adds a dependency, a signing key and an appcast per release. Sparkle's update window uses the standard macOS look.** |

The user picked **B**.

## Design

### Versioning
- `project.yml` gains `CURRENT_PROJECT_VERSION: 1`. `MARKETING_VERSION` stays the user-facing version.
- `release.sh <version>`:
  - sets `MARKETING_VERSION` to `<version>` and increments `CURRENT_PROJECT_VERSION`
  - commits "Release <version>" on `main` and tags it `v<version>`
- It refuses to run with a dirty tree, an existing tag, a version that isn't higher than the current one, or a branch other than `main`.

### Release script (`scripts/release.sh`)
1. **Preflight:** clean tree, on `main` and up to date with `origin`, tools present (`xcodegen`, `xcodebuild`, `gh` signed in, notary profile works, Sparkle tools found).
2. **Bump** the version and run `xcodegen generate`.
3. **Run the tests** with `swift test --package-path Packages/WaxwaneKit`.
4. **Archive and export:**
   - `xcodebuild archive` for the Release configuration.
   - `xcodebuild -exportArchive` with `ExportOptions.plist`: method `developer-id`, manual signing, the Developer ID Application certificate, team `B22K597J7Z`.
   - Export re-signs the app and the embedded Sparkle.framework, with a timestamp and the Hardened Runtime.
5. **Notarize the app:** zip it with `ditto`, run `xcrun notarytool submit --keychain-profile waxwane-notary --wait`, then `xcrun stapler staple` the app.
6. **Make the DMG:** `Waxwane-<version>.dmg`, containing the app and an `/Applications` symlink, built with `hdiutil`. Then `codesign` it with the Developer ID, notarize it, and staple it.
7. **Verify:** `spctl -a -vv -t exec` on the app, `spctl -a -t open --context context:primary-signature` on the DMG, and `stapler validate` on both.
8. **Appcast:**
   - `sign_update` (from Sparkle's SwiftPM artifact) signs the DMG.
   - The script writes `appcast.xml` from a template with one item: `sparkle:version` (build), `sparkle:shortVersionString`, `sparkle:minimumSystemVersion` 26.0, a `releaseNotesLink` to the GitHub release page, and an enclosure pointing at `https://github.com/PxFoundry/Waxwane/releases/download/v<version>/Waxwane-<version>.dmg` with its length and `edSignature`.
9. **Confirm**, then:
   - push the release commit and tag
   - `gh release create v<version> Waxwane-<version>.dmg appcast.xml --title "Waxwane <version>" --notes-file <notes>`, with the same Markdown notes the appcast embeds for Sparkle's window (from `--notes-file`, or the commit subjects since the latest release)
10. Build outputs go in `build/release/<version>/`, which is git-ignored.

### One-time setup (`scripts/release-setup.md`, linked from the README)
- **Notarization profile:** `xcrun notarytool store-credentials waxwane-notary --apple-id <id> --team-id B22K597J7Z`. The app-specific password is entered in a private prompt and stored in the Keychain.
- **Sparkle key:** Sparkle's `generate_keys` creates an EdDSA key in the Keychain and prints the public key, which goes into the app's Info.plist as `SUPublicEDKey`.
- **Back up the private key** with `generate_keys -x <file>` and keep it somewhere safe. Losing it means existing installs can't verify future updates.

### Feed
- `SUFeedURL` = `https://github.com/PxFoundry/Waxwane/releases/latest/download/appcast.xml`. GitHub redirects this to the newest non-prerelease release's asset.
- The appcast only needs the newest item.
- **Testing override:** the launch argument `-WaxwaneUpdateFeedURL <url>` replaces the feed URL through `SPUUpdaterDelegate.feedURLString(for:)`, for testing against a local appcast. It's safe to allow in Release builds, because an update must still match the EdDSA key built into the app.

### App integration
- **Dependency:** Sparkle 2.10.1 or later (SwiftPM), linked by the **app target only**. WaxwaneKit stays free of Sparkle.
- **Info.plist:** a new `Waxwane/Info.plist` holds the custom keys, merged with the generated plist (`INFOPLIST_FILE` plus `GENERATE_INFOPLIST_FILE`):
  - `SUFeedURL`
  - `SUPublicEDKey`
  - `SUEnableAutomaticChecks` YES, so Sparkle doesn't ask for permission on first launch; the Settings toggle controls it
  - `SUScheduledCheckInterval` 86400
  - `SUAllowsAutomaticUpdates` NO, so it always asks
- **WaxwaneKit `AppUpdateStatus`:** a `@MainActor @Observable` model holding:
  - `availableVersion: String?`
  - `isChecking: Bool`
  - `automaticallyChecks: Bool`
  - `canCheck: Bool`
  - `isEnabled: Bool`, false in debug builds without the flag

  It also takes the action closures `checkForUpdates` and `setAutomaticallyChecks`. Tests drive it through those closures.
- **App target `SparkleUpdater`:**
  - Owns `SPUStandardUpdaterController`.
  - Sets itself as the `SPUUpdaterDelegate` (for the feed override) and the `SPUStandardUserDriverDelegate`.
  - Updates `AppUpdateStatus`.
- **Gentle reminders,** following Sparkle's guidance for background (LSUIElement) apps:
  - `supportsGentleScheduledUpdateReminders` = true.
  - For scheduled checks, `standardUserDriverShouldHandleShowingScheduledUpdate(_:andInImmediateFocus:)` returns false. Waxwane shows its own badge instead of popping a window over the user's work.
  - `standardUserDriverWillHandleShowingUpdate(_:forUpdate:state:)` sets `availableVersion` to the item's `displayVersionString`.
  - `standardUserDriverDidReceiveUserAttention(forUpdate:)` and `standardUserDriverWillFinishUpdateSession()` clear it.
- **Clicking the badge** or **Install** calls `updater.checkForUpdates()`. That brings up Sparkle's window for the found update, which asks before downloading and installing. The app activates first, because it's LSUIElement and the window would otherwise open behind other apps.
- **Debug builds:** the updater isn't started (`startingUpdater: false`) unless the app is launched with `-WaxwaneEnableUpdates YES`. Settings shows "Updates are off in debug builds."

### UI
- **Footer:**
  - `FooterModel` gains `appUpdateBadge: String?` = "Waxwane Update Available".
  - The existing cswap badge stays.
  - Both badges become buttons: the Waxwane one starts the install, and the cswap one opens Settings.
  - The existing `ViewThatFits` fallback moves the badges onto their own line when there isn't room.
- **Settings, new "Waxwane" section** at the top of the list's lower half, before claude-swap:
  - "Version 0.1.0 (1)" from `AboutFooterModel`.
  - When an update is available: "Waxwane Update Available (x.y.z)" with an **Install** button.
  - **Check for Updates** (disabled while a check runs).
  - Toggle **Check for updates automatically**.
- The bottom credit footer is unchanged.

### Docs
- **README:**
  - "Installing" gets a "Download the latest release" path first, with building from source second.
  - "Updates → Waxwane" is rewritten for Sparkle: daily check, badge, asks before installing.
  - "Releasing" covers the script and the one-time setup.
- `docs/releasing.md` holds the full release runbook, including key backup and troubleshooting.

## Testing

- **WaxwaneKit unit tests (Swift Testing):**
  - `AppUpdateStatus` state changes and action wiring.
  - `FooterModel` with both badges, either badge, or neither.
  - The Settings "Waxwane" section presentation, if it's made into a model.
  - Any string helpers the release flow needs on the Swift side (none expected).
- **The release script:**
  - Has a `--dry-run` mode that runs every step except notarization, push and publish. It signs locally and writes the appcast to `build/`.
  - Is checked with `shellcheck` where available.
- **End to end before the first publish:**
  1. Build and notarize v0.1.0 build 1 and install it in `/Applications`.
  2. Build a v0.1.1 build 2 DMG and appcast into `build/` and serve it locally (`python3 -m http.server`).
  3. Launch the installed app with `-WaxwaneUpdateFeedURL http://localhost:<port>/appcast.xml` and confirm: badge shown, then Install, then Sparkle downloads, verifies, replaces and relaunches. Exactly one Waxwane and one `cswap auto` run afterwards, and the version reads 0.1.1 (2).
  4. Remove the test install, and reset the version bump if it wasn't released.
- **Publishing the first real release (v0.1.0) is outward-facing,** so it needs the user's go-ahead at the script's confirmation step.

## Left to the builder

- The exact XcodeGen syntax for the SwiftPM dependency and the Info.plist merge.
- Where Sparkle's `sign_update` and `generate_keys` live after the package resolves (the SwiftPM artifact's `bin/`). The script finds them through `xcodebuild -resolvePackageDependencies` and the artifacts path.
- The DMG's window layout: a plain app plus Applications symlink is enough. No background art in v1.
- The exact wording of Settings strings, other than the ones named above.
