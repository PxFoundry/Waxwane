#!/usr/bin/env bash
#
# Builds a Developer ID–signed, notarized Waxwane DMG and publishes it as a GitHub release with a
# Sparkle appcast. See docs/releasing.md.
#
#   scripts/release.sh [--dry-run] [--notes-file <path>] [--build <number>] <version>
#
# --dry-run    Build, sign, package and write the appcast into build/release/<version>/, but don't
#              notarize, commit, tag, push or publish.
# --build      Use this build number instead of the one after the latest release's (for testing).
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
    previous_build="$(git show "$latest_tag:project.yml" | sed -n 's/^ *CURRENT_PROJECT_VERSION: *//p' | head -1)"
    [[ "$previous_build" =~ ^[0-9]+$ || -n "$build_override" ]] \
        || die "couldn't read CURRENT_PROJECT_VERSION from project.yml at $latest_tag; pass --build"
    build=$((${previous_build:-0} + 1))
else
    build=1
fi
[[ -n "$build_override" ]] && build="$build_override"
echo "Waxwane $version, build $build (latest release: ${latest_tag:-none})"

step "Checking tools"
for tool in xcodegen xcodebuild diskutil ditto codesign xmllint; do
    command -v "$tool" >/dev/null || die "$tool isn't installed"
done
# The certificate's SHA-1, so signing can't pick another team's Developer ID.
identity_hash="$(security find-identity -v -p codesigning | awk -v want="$IDENTITY: .*\\($TEAM_ID\\)" '$0 ~ want { print $2; exit }')"
[[ -n "$identity_hash" ]] || die "no \"$IDENTITY\" certificate for team $TEAM_ID in the Keychain"
if ! $dry_run; then
    command -v gh >/dev/null || die "gh isn't installed"
    gh auth status >/dev/null 2>&1 || die "gh isn't signed in; run gh auth login"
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

step "Building the Release archive"
xcodegen generate --quiet
xcodebuild -resolvePackageDependencies -project Waxwane.xcodeproj -scheme Waxwane \
    -clonedSourcePackagesDirPath "$packages" >"$out/resolve.log" 2>&1 || { tail -20 "$out/resolve.log"; die "couldn't resolve packages"; }
sign_update="$packages/artifacts/sparkle/Sparkle/bin/sign_update"
[[ -x "$sign_update" ]] || die "Sparkle's sign_update wasn't found at $sign_update"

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

# Submits a file for notarization and waits; fails with Apple's log when it isn't accepted.
notarize() {
    local file="$1" result id status
    result="$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
    id="$(plutil -extract id raw - <<<"$result")"
    status="$(plutil -extract status raw - <<<"$result")"
    echo "notarization $id: $status"
    if [[ "$status" != "Accepted" ]]; then
        xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" || true
        die "Apple didn't accept $(basename "$file")"
    fi
    notary_ids+=("$id")
}
notary_ids=()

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
read -r -p "Publish Waxwane $version to GitHub? [y/N] " answer
[[ "$answer" == "y" ]] || { echo "Not published. The build is in $out."; exit 0; }

step "Committing and tagging"
sed -i '' -E "s/^( *MARKETING_VERSION:) .*/\1 $version/; s/^( *CURRENT_PROJECT_VERSION:) .*/\1 $build/" project.yml
git add project.yml
git commit --quiet -m "Release $version"
git tag -a "v$version" -m "Waxwane $version"
git push --quiet origin main "v$version"

step "Publishing the GitHub release"
gh release create "v$version" "$dmg" "$out/appcast.xml" --repo "$REPO" --title "Waxwane $version" --notes-file "$notes"
