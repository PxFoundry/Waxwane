#!/usr/bin/env bash
#
# Builds a Developer ID–signed, notarized Waxwane DMG and publishes it as a GitHub release with a
# Sparkle appcast. See docs/releasing.md.
#
#   scripts/release.sh [--dry-run] [--notes-file <path>] [--build <number>] <version>
#
# --dry-run    Build, sign, package and write the appcast into build/release/<version>/, but don't
#              notarize, commit, tag, push or publish.
# --build      Use this build number instead of the one after the latest release's (for testing;
#              a real release only takes one higher than the latest release's).
# --notes-file Release notes (Markdown) for Sparkle's update window and GitHub; without it, they list
#              the commits since the latest release.

set -euo pipefail

readonly TEAM_ID="B22K597J7Z"
readonly IDENTITY="Developer ID Application"
readonly NOTARY_PROFILE="waxwane-notary"
readonly SPARKLE_ACCOUNT="app.pxfoundry.waxwane"
readonly REPO="PxFoundry/Waxwane"
readonly MIN_SYSTEM="26.0"

die() { echo "release: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

# MARK: Steps
#
# The steps that only run for a real release, plus the Sparkle key check, are functions so that
# scripts/tests/release-tests.sh can load this file and test them with stand-in commands.

# Submits a file for notarization and waits; fails with Apple's log when it isn't accepted.
# notarytool can exit non-zero with a result (a rejected submission) or without one (a login or
# network error, which it prints to stderr), so its exit code alone doesn't end the script.
notarize() {
    local file="$1" name result="" id="" status=""
    name="$(basename "$file")"
    result="$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" \
        --wait --timeout 1h --output-format json)" || true
    id="$(plutil -extract id raw - <<<"$result" 2>/dev/null)" || id=""
    status="$(plutil -extract status raw - <<<"$result" 2>/dev/null)" || status=""
    if [[ -z "$status" ]]; then
        [[ -z "$result" ]] || echo "$result" >&2
        die "couldn't notarize $name${id:+ (submission $id)}; see notarytool's message above"
    fi
    echo "notarization $id: $status"
    if [[ "$status" != "Accepted" ]]; then
        [[ -z "$id" ]] || xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" || true
        die "Apple didn't accept $name (status: $status)"
    fi
    notary_ids+=("$id")
}
notary_ids=()

# Fails unless the Sparkle key in the Keychain matches the app's SUPublicEDKey. Otherwise every
# installed copy would offer the update, download it and then refuse to install it.
check_sparkle_key() {
    local generate_keys="$1" app="$2" app_key keychain_key
    app_key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$app/Contents/Info.plist" 2>/dev/null)" \
        || die "the app has no SUPublicEDKey"
    keychain_key="$("$generate_keys" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null)" \
        || die "no Sparkle key in the Keychain under $SPARKLE_ACCOUNT; see docs/releasing.md"
    [[ "$keychain_key" == "$app_key" ]] \
        || die "the Sparkle key in the Keychain ($keychain_key) doesn't match SUPublicEDKey in the app ($app_key); installed copies would refuse this update"
}

# Fails unless gh is signed in with an account that can publish releases on the repo.
check_gh() {
    command -v gh >/dev/null || die "gh isn't installed"
    gh auth status >/dev/null 2>&1 || die "gh isn't signed in; run gh auth login"
    [[ "$(gh api "repos/$REPO" --jq .permissions.push 2>/dev/null)" == "true" ]] \
        || die "gh's active account can't push to $REPO; switch with gh auth switch, or sign in with gh auth login"
}

# Sets the version in project.yml, commits it when that changed it, and tags the commit. The first
# release's version is usually in project.yml already, so there's nothing to commit.
release_committed=false
commit_release() {
    local version="$1" build="$2"
    sed -i '' -E "s/^( *MARKETING_VERSION:) .*/\1 $version/; s/^( *CURRENT_PROJECT_VERSION:) .*/\1 $build/" project.yml
    # The next release reads its build number from this file, so it has to be right.
    if ! grep -qE "^ *MARKETING_VERSION: ${version//./\\.}\$" project.yml \
        || ! grep -qE "^ *CURRENT_PROJECT_VERSION: $build\$" project.yml; then
        git checkout -- project.yml
        die "couldn't set MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml"
    fi
    git add project.yml
    if ! git diff --cached --quiet; then
        git commit --quiet -m "Release $version"
        release_committed=true
    fi
    git tag -a "v$version" -m "Waxwane $version"
}

# The gh command that publishes the release, shell-quoted, for recovery messages.
gh_release_command() {
    local version="$1" dmg="$2" appcast="$3" notes="$4"
    printf 'gh release create v%s %q %q --repo %s --title %q --notes-file %q' \
        "$version" "$dmg" "$appcast" "$REPO" "Waxwane $version" "$notes"
}

# Pushes main and the release tag together: if either is rejected, neither is pushed.
push_release() {
    local version="$1"
    local undo="git tag -d v$version"
    $release_committed && undo+=" && git reset --hard HEAD~1"
    git push --quiet --atomic origin main "v$version" \
        || die "couldn't push main and v$version, so nothing is public. Undo the local commit and tag with: $undo"
}

# Creates the GitHub release with the DMG and appcast attached.
publish_github() {
    local version="$1" dmg="$2" appcast="$3" notes="$4"
    gh release create "v$version" "$dmg" "$appcast" --repo "$REPO" --title "Waxwane $version" --notes-file "$notes" \
        || die "main and v$version are pushed, but the GitHub release wasn't created, so installed copies won't see it yet. Finish it with: $(gh_release_command "$@")"
}

# Prints the build number for this release: the latest release's CURRENT_PROJECT_VERSION plus one,
# 1 with no earlier release, or the --build override.
next_build() {
    local latest_tag="$1" override="$2" real="$3" previous=""
    if [[ -n "$latest_tag" ]]; then
        previous="$(git show "$latest_tag:project.yml" | sed -n 's/^ *CURRENT_PROJECT_VERSION: *//p' | head -1)"
        [[ "$previous" =~ ^[0-9]+$ || -n "$override" ]] \
            || die "couldn't read CURRENT_PROJECT_VERSION from project.yml at $latest_tag; pass --build"
    fi
    # Sparkle only offers a higher build, so a real release with a lower one would reach nobody.
    if [[ -n "$override" && "$real" == true && "$previous" =~ ^[0-9]+$ ]] && ((override <= previous)); then
        die "--build $override isn't higher than $latest_tag's build $previous, so installed copies would never be offered it"
    fi
    if [[ -n "$override" ]]; then
        echo "$override"
    elif [[ -n "$previous" ]]; then
        echo $((previous + 1))
    else
        echo 1
    fi
}

# Asks before publishing; anything but "y" stops with nothing published.
confirm_publish() {
    local version="$1" out="$2" answer=""
    # With no terminal, read hits the end of its input; that's a "no", not an error.
    read -r -p "Publish Waxwane $version to GitHub? [y/N] " answer || answer=""
    [[ "$answer" == "y" ]] || { echo "Not published. The build is in $out."; return 1; }
}

# The tests load the functions above and stop here.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

dry_run=false
notes_file=""
build_override=""
version=""
while (($#)); do
    case "$1" in
        --dry-run) dry_run=true ;;
        --notes-file) notes_file="${2:?--notes-file needs a path}"; shift ;;
        --build) build_override="${2:?--build needs a number}"; shift ;;
        -h | --help) sed -n '2,13p' "$0"; exit 0 ;;
        -*) die "unknown option $1" ;;
        *) [[ -z "$version" ]] || die "only one version, please"; version="$1" ;;
    esac
    shift
done
[[ -n "$version" ]] || die "usage: scripts/release.sh [--dry-run] [--notes-file <path>] [--build <n>] <version>"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must look like 1.2.3, not $version"
[[ -z "$build_override" || "$build_override" =~ ^[0-9]+$ ]] || die "--build must be a whole number"
[[ -z "$notes_file" || -f "$notes_file" ]] || die "no notes file at $notes_file"

cd "$(git rev-parse --show-toplevel)"

# MARK: Preflight

step "Checking the repository"
if ! $dry_run; then
    branch="$(git branch --show-current)"
    [[ "$branch" == "main" ]] || die "releases are made from main, not ${branch:-a detached HEAD}"
    [[ -z "$(git status --porcelain)" ]] || die "the working tree has changes; commit or stash them first"
    git fetch --quiet origin main --tags
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main isn't the same as origin/main; pull or push first"
fi

latest_tag="$(git tag -l 'v*' --sort=-v:refname | head -1)"
if [[ -n "$latest_tag" ]]; then
    latest="${latest_tag#v}"
    [[ "$latest" != "$version" && "$(printf '%s\n%s\n' "$latest" "$version" | sort -V | tail -1)" == "$version" ]] \
        || die "$version isn't newer than the latest release, $latest"
    git rev-parse -q --verify "refs/tags/v$version" >/dev/null && die "tag v$version already exists"
fi
real_run=true
$dry_run && real_run=false
build="$(next_build "$latest_tag" "$build_override" "$real_run")"
echo "Waxwane $version, build $build (latest release: ${latest_tag:-none})"

step "Checking tools"
for tool in xcodegen xcodebuild diskutil ditto codesign xmllint; do
    command -v "$tool" >/dev/null || die "$tool isn't installed"
done
# The certificate's SHA-1, so signing can't pick another team's Developer ID.
identity_hash="$(security find-identity -v -p codesigning | awk -v want="$IDENTITY: .*\\($TEAM_ID\\)" '$0 ~ want { print $2; exit }')"
[[ -n "$identity_hash" ]] || die "no \"$IDENTITY\" certificate for team $TEAM_ID in the Keychain"
if ! $dry_run; then
    check_gh
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
        || die "no notarization login saved as \"$NOTARY_PROFILE\"; see docs/releasing.md"
fi

out="build/release/$version"
packages="build/release/SourcePackages"
rm -rf "$out"
mkdir -p "$out"

# MARK: Build

step "Running the tests"
swift test --package-path Packages/WaxwaneKit >"$out/tests.log" 2>&1 || { tail -20 "$out/tests.log"; die "tests failed"; }
tail -1 "$out/tests.log"
bash scripts/tests/release-tests.sh >"$out/release-tests.log" 2>&1 || { cat "$out/release-tests.log"; die "release script tests failed"; }
tail -1 "$out/release-tests.log"

step "Building the Release archive"
xcodegen generate --quiet
xcodebuild -resolvePackageDependencies -project Waxwane.xcodeproj -scheme Waxwane \
    -clonedSourcePackagesDirPath "$packages" >"$out/resolve.log" 2>&1 || { tail -20 "$out/resolve.log"; die "couldn't resolve packages"; }
sign_update="$packages/artifacts/sparkle/Sparkle/bin/sign_update"
generate_keys="$packages/artifacts/sparkle/Sparkle/bin/generate_keys"
[[ -x "$sign_update" && -x "$generate_keys" ]] || die "Sparkle's tools weren't found in $(dirname "$sign_update")"

xcodebuild archive -project Waxwane.xcodeproj -scheme Waxwane -configuration Release \
    -destination 'generic/platform=macOS' \
    -archivePath "$out/Waxwane.xcarchive" -clonedSourcePackagesDirPath "$packages" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
    CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual \
    >"$out/archive.log" 2>&1 || { grep -E 'error:' "$out/archive.log" | head -20; die "the archive failed; see $out/archive.log"; }

step "Exporting with the Developer ID"
xcodebuild -exportArchive -archivePath "$out/Waxwane.xcarchive" \
    -exportOptionsPlist scripts/ExportOptions.plist -exportPath "$out/export" \
    >"$out/export.log" 2>&1 || { tail -20 "$out/export.log"; die "the export failed; see $out/export.log"; }
app="$out/export/Waxwane.app"
codesign --verify --deep --strict --verbose=2 "$app" 2>&1 | tail -2
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")" == "$build" ]] \
    || die "the exported app has the wrong build number"
check_sparkle_key "$generate_keys" "$app"


if ! $dry_run; then
    step "Notarizing the app"
    ditto -c -k --keepParent "$app" "$out/Waxwane-notarize.zip"
    notarize "$out/Waxwane-notarize.zip"
    rm "$out/Waxwane-notarize.zip"
    xcrun stapler staple "$app"
fi

# MARK: Package

step "Making the DMG"
dmg="$out/Waxwane-$version.dmg"
stage="$out/dmg"
mkdir -p "$stage"
ditto "$app" "$stage/Waxwane.app"
ln -s /Applications "$stage/Applications"
diskutil image create from --format UDZO --volumeName "Waxwane" "$stage" "$dmg" >"$out/dmg.log" 2>&1 \
    || { cat "$out/dmg.log"; die "couldn't make the DMG"; }
rm -rf "$stage"
codesign --sign "$identity_hash" --timestamp "$dmg"

if ! $dry_run; then
    step "Notarizing the DMG"
    notarize "$dmg"
    xcrun stapler staple "$dmg"

    step "Checking Gatekeeper"
    spctl -a -vv -t exec "$app"
    spctl -a -vv -t open --context context:primary-signature "$dmg"
    xcrun stapler validate "$app"
    xcrun stapler validate "$dmg"
fi

step "Writing the release notes"
# One set of notes for both Sparkle's update window and the GitHub release.
notes="$out/notes.md"
if [[ -n "$notes_file" ]]; then
    cp "$notes_file" "$notes"
elif [[ -n "$latest_tag" ]]; then
    { git log --no-merges --format='- %s' "$latest_tag..HEAD" | grep -v '^- Release [0-9]' || true; } >"$notes"
    [[ -s "$notes" ]] || echo "- Small fixes and improvements." >"$notes"
else
    echo "The first release of Waxwane." >"$notes"
fi
cat "$notes"

step "Writing the appcast"
# The notes go in a CDATA section, so split any "]]>" in them across two sections.
notes_cdata="$(sed 's/]]>/]]]]><![CDATA[>/g' "$notes")"
signature="$("$sign_update" --account "$SPARKLE_ACCOUNT" "$dmg")"
[[ "$signature" == *edSignature=* ]] || die "sign_update didn't sign the DMG: $signature"
pub_date="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
cat >"$out/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>Waxwane</title>
        <link>https://github.com/$REPO</link>
        <item>
            <title>Waxwane $version</title>
            <pubDate>$pub_date</pubDate>
            <sparkle:version>$build</sparkle:version>
            <sparkle:shortVersionString>$version</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$MIN_SYSTEM</sparkle:minimumSystemVersion>
            <description sparkle:format="markdown"><![CDATA[$notes_cdata]]></description>
            <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases</sparkle:fullReleaseNotesLink>
            <enclosure url="https://github.com/$REPO/releases/download/v$version/Waxwane-$version.dmg" type="application/octet-stream" $signature />
        </item>
    </channel>
</rss>
EOF
xmllint --noout "$out/appcast.xml"

# MARK: Publish

echo
echo "Waxwane $version (build $build)"
echo "  DMG:      $dmg ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
echo "  Appcast:  $out/appcast.xml"
((${#notary_ids[@]})) && echo "  Notarized: ${notary_ids[*]}"

if $dry_run; then
    echo
    echo "Dry run: not notarized, and nothing was committed, tagged, pushed or published."
    exit 0
fi

echo
confirm_publish "$version" "$out" || exit 0

step "Committing and tagging"
commit_release "$version" "$build"
push_release "$version"

step "Publishing the GitHub release"
publish_github "$version" "$dmg" "$out/appcast.xml" "$notes"
