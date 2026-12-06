# Releasing Waxwane

A release is a Developer ID–signed, notarized `Waxwane-<version>.dmg` plus an `appcast.xml`, published as a GitHub release on [PxFoundry/Waxwane](https://github.com/PxFoundry/Waxwane/releases). Copies of Waxwane already installed read that appcast once a day through [Sparkle](https://sparkle-project.org) and offer the update.

One command does it all:

```sh
scripts/release.sh 0.2.0
```

## One-time setup

You need these once per Mac you release from.

### 1. Developer ID certificate

The script signs with the **Developer ID Application** certificate for team `B22K597J7Z`, which must be in your login Keychain:

```sh
security find-identity -v -p codesigning | grep "Developer ID Application"
```

If it's missing, create or download it in Xcode → Settings → Accounts → Manage Certificates, or at developer.apple.com.

### 2. Notarization login

Apple's notary service needs an Apple ID login. Make an app-specific password at [account.apple.com](https://account.apple.com) → Sign-In and Security → App-Specific Passwords, then save it in the Keychain under the name the script uses:

```sh
xcrun notarytool store-credentials waxwane-notary --apple-id <your Apple ID> --team-id B22K597J7Z
```

It asks for the app-specific password and stores it in the Keychain. Nothing goes into the repo. To check it works:

```sh
xcrun notarytool history --keychain-profile waxwane-notary
```

### 3. Sparkle signing key

Every update is signed with an EdDSA key. The private half lives in your login Keychain under the account `app.pxfoundry.waxwane`. The public half is in `Waxwane/Info.plist` as `SUPublicEDKey`, so installed copies can check that an update really came from you.

Sparkle's tools appear once the package is resolved:

```sh
xcodegen generate
xcodebuild -resolvePackageDependencies -project Waxwane.xcodeproj -scheme Waxwane
SPARKLE_BIN="$(dirname "$(find ~/Library/Developer/Xcode/DerivedData/Waxwane-*/SourcePackages/artifacts -name generate_keys -type f | head -1)")"
```

- **Show the public key:** `"$SPARKLE_BIN/generate_keys" --account app.pxfoundry.waxwane -p`. It must match `SUPublicEDKey` in `Waxwane/Info.plist`.
- **Back up the private key** and keep the file somewhere safe, such as a password manager. Export it outside the repository, then delete the file once it's stored:

  ```sh
  "$SPARKLE_BIN/generate_keys" --account app.pxfoundry.waxwane -x ~/Desktop/waxwane-sparkle-private-key
  ```

  Never commit this file. Anyone with it can sign updates that every installed Waxwane will trust. `.gitignore` covers its name, and certificate and key files, as a backstop.

  If the key is lost, installed copies can never verify another update. You'd have to ship a new public key, and everyone would have to reinstall by hand once.
- **Set up another Mac** by importing the backup: `"$SPARKLE_BIN/generate_keys" --account app.pxfoundry.waxwane -f ~/Desktop/waxwane-sparkle-private-key`, then delete the file.

### 4. GitHub CLI

`gh auth login`, with an account that can push to PxFoundry/Waxwane. If you're signed in to more than one account, make that one active with `gh auth switch`. The script checks this before building.

## Making a release

1. Merge what you want to ship into `main`, and push it.
2. Try a dry run first. It builds, signs and packages into `build/release/<version>/`, but doesn't notarize, commit, tag, push or publish:

   ```sh
   scripts/release.sh --dry-run 0.2.0
   ```

3. Run it for real:

   ```sh
   scripts/release.sh 0.2.0
   # or, with your own release notes:
   scripts/release.sh --notes-file notes.md 0.2.0
   ```

   The release notes show in Sparkle's update window and on the GitHub release. Write them in Markdown. Without `--notes-file`, they list the commit subjects since the latest release, leaving out "Release x.y.z" commits. The first release just says so. The script prints the notes and saves them to `build/release/<version>/notes.md`.

   Notarization usually takes a few minutes per submission, and there are two: the app, then the DMG. At the end the script shows a summary and asks **Publish Waxwane 0.2.0 to GitHub? [y/N]**. Anything but `y` stops there, leaving the build in `build/release/0.2.0/` and git untouched.

4. On `y` it does the following:
   1. Sets `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, and commits them as "Release 0.2.0".
   2. Tags the commit `v0.2.0` and pushes `main` and the tag together. If either push is rejected, neither goes through. When `project.yml` already has the version, as it does for the first release, there's nothing to commit and the tag goes on the current commit.
   3. Creates the GitHub release with the DMG and `appcast.xml` attached.

Installed copies pick it up at their next daily check, or straight away with **Settings → Waxwane → Check for Updates**.

## What the script checks

- **Before building:**
  - The version looks like `1.2.3` and is newer than the latest `v*` tag.
  - A real run is on a clean `main` that matches `origin/main`.
  - The Developer ID certificate, the notarization login and `gh` are all set up.
- **The build number** is the latest release's `CURRENT_PROJECT_VERSION` plus one, or 1 for the first release. Sparkle compares build numbers, so each release must have a higher one. `--build <n>` overrides it, for testing. A real release refuses a build number that isn't higher than the latest release's, since installed copies would never be offered it.
- **The tests** must pass: the WaxwaneKit tests, and `scripts/tests/release-tests.sh`. The second set covers the steps a dry run never reaches (notarizing, committing, tagging, pushing and publishing) using stand-ins for `xcrun`, `gh` and `generate_keys`. Run it by itself with `bash scripts/tests/release-tests.sh`.
- **The Sparkle key:** the key in your Keychain must match `SUPublicEDKey` in the app, or installed copies would download the update and refuse to install it. Dry runs check this too.
- **Signing:** the exported app passes `codesign --verify --deep --strict`.
- **Notarization:** the app and the DMG are both notarized and stapled, and pass `spctl` and `stapler validate`.
- **The appcast** is valid XML with a Sparkle signature.

## Testing an update locally

You can try the whole update flow without publishing anything:

1. Make an older build and install it:
   ```sh
   scripts/release.sh --dry-run 0.1.0
   ditto build/release/0.1.0/export/Waxwane.app /Applications/Waxwane.app
   ```
2. Make a newer build:
   ```sh
   scripts/release.sh --dry-run --build 2 0.1.1
   ```
3. Edit `build/release/0.1.1/appcast.xml` so the enclosure `url` is `http://localhost:8765/Waxwane-0.1.1.dmg`. Then serve that folder:
   ```sh
   python3 -m http.server 8765 --directory build/release/0.1.1
   ```
4. Quit Waxwane, then start the installed copy pointed at the local appcast:
   ```sh
   open -a /Applications/Waxwane.app --args -WaxwaneUpdateFeedURL http://localhost:8765/appcast.xml
   ```
5. Click **Settings → Waxwane → Check for Updates**, then **Install Update** in Sparkle's window. Waxwane quits, updates and relaunches as 0.1.1 (2).

The feed override works in any build. An update still has to be signed with your Sparkle key, so a different feed can't install anything you didn't sign.

Debug builds don't check for updates unless launched with `-WaxwaneEnableUpdates YES`.

## Troubleshooting

- **"Apple didn't accept Waxwane-….zip":** the script prints Apple's log. Usually an unsigned nested binary or a missing Hardened Runtime. To see a past log: `xcrun notarytool log <id> --keychain-profile waxwane-notary`.
- **The Developer ID certificate has expired:** renew it at developer.apple.com. Existing releases keep working because they're timestamped; new ones need the new certificate.
- **The notarization login stops working:** app-specific passwords are revoked when you change your Apple ID password. Make a new one and run `store-credentials` again.
- **`sign_update` can't find the key:** the Keychain account must be `app.pxfoundry.waxwane`. Import your backup with `generate_keys -f`.
- **"couldn't push main and v…":** nothing is public. Usually `origin/main` moved while the release was notarizing. Undo the local commit and tag with the command the script printed, pull, and run the release again.
- **"main and v… are pushed, but the GitHub release wasn't created":** the script printed the `gh release create` command that finishes the release with the files in `build/release/<version>/`. Fix the problem (often `gh` signed in with the wrong account) and run that command. Installed copies don't see anything until the release exists, because they read the appcast from the latest release.
- **"the Sparkle key in the Keychain doesn't match SUPublicEDKey":** this Mac has a different signing key. Import your backup with `generate_keys -f`, as in step 3 of the setup.
- **A release went out broken:** publish a fixed release with a higher version. Deleting a release doesn't uninstall it, and Sparkle never downgrades.
