#!/usr/bin/env bash
# Removes what the project regenerates on its own, so it's safe to clear between
# working sessions, and prints each item removed with its size and the total freed.
#
# Always removed:
#   build/                 Release-script and command-line build output, and the
#                          Sparkle tools the release script resolves into
#                          build/release/SourcePackages. Release builds in
#                          build/release/<version>/ are kept (see --releases).
#   Packages/WaxwaneKit/.build
#                          SwiftPM's build of WaxwaneKit from `swift test`.
#   Waxwane.xcodeproj      The project XcodeGen generates from project.yml.
#                          Run `xcodegen generate` to get it back.
#   .DS_Store              Finder's folder view settings.
#   *.xcuserstate          Xcode's window and tab state.
#   DerivedData            Xcode's DerivedData folders for this project
#                          (~/Library/Developer/Xcode/DerivedData/Waxwane-*).
#
# Options:
#   --releases             Also remove release builds in build/release/<version>/.
#                          Each holds the notarized DMG, the appcast and the
#                          .xcarchive with the debug symbols for that build, which
#                          a rebuild can't reproduce. The published DMG and appcast
#                          stay on GitHub.
#   --keep-project         Keep Waxwane.xcodeproj.
#   --no-derived-data      Keep Xcode's DerivedData folders for this project.
#   --superpowers          Also remove .superpowers/, the task notes past planning
#                          sessions left behind. Skip it while a plan is still
#                          being worked through.
#   --dry-run, -n          List what would be removed, with sizes, without deleting
#                          anything.
#
# Left alone while in use: build output while xcodebuild, swift-build or
# scripts/release.sh is running; Waxwane.xcodeproj while Xcode is open; and
# DerivedData while a Waxwane built there is running.
#
# Never touched: source, designs/ and docs/, the installed /Applications/Waxwane.app,
# Waxwane's settings in ~/Library/Application Support/Waxwane, and the Keychain.
#
# Usage:
#   scripts/cleanup.sh [--dry-run] [--releases] [--keep-project] [--no-derived-data] [--superpowers]
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
derived_data_root="$HOME/Library/Developer/Xcode/DerivedData"

dry_run=false
include_releases=false
include_project=true
include_derived_data=true
include_superpowers=false

usage() {
    sed -n '2,42p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

for argument in "$@"; do
    case "$argument" in
        -n | --dry-run) dry_run=true ;;
        --releases) include_releases=true ;;
        --keep-project) include_project=false ;;
        --no-derived-data) include_derived_data=false ;;
        --superpowers) include_superpowers=true ;;
        -h | --help) usage; exit 0 ;;
        *) echo "Unknown option: $argument" >&2; usage >&2; exit 64 ;;
    esac
done

# Formats a size in KB as KB, MB or GB.
human_size() {
    awk -v kb="$1" 'BEGIN {
        if (kb >= 1048576)   printf "%.2f GB", kb / 1048576
        else if (kb >= 1024) printf "%.1f MB", kb / 1024
        else                 printf "%d KB", kb
    }'
}

total_kb=0
removed_count=0
removed_paths=()

# Removes one file or folder, printing its size and path. Something inside a path
# already removed is skipped, so a dry run doesn't count it twice.
remove_item() {
    local path="$1" removed
    [[ -e "$path" || -L "$path" ]] || return 0
    for removed in ${removed_paths[@]+"${removed_paths[@]}"}; do
        [[ "$path" == "$removed" || "$path" == "$removed"/* ]] && return 0
    done
    removed_paths+=("$path")
    local kb
    kb=$(du -sk "$path" 2>/dev/null | awk '{print $1}')
    kb=${kb:-0}
    if ! $dry_run; then
        rm -rf "$path"
    fi
    local shown="${path#"$project_root"/}"
    shown="${shown/#$HOME/~}"
    printf "  %10s  %s\n" "$(human_size "$kb")" "$shown"
    total_kb=$((total_kb + kb))
    removed_count=$((removed_count + 1))
}

if $dry_run; then
    echo "Dry run: nothing will be deleted."
fi
echo "Cleaning $project_root"
echo

# Prints why something is left alone.
noted=false
note() { echo "$1"; noted=true; }

# A build or release running now writes into build/, .build and DerivedData.
build_running=false
if pgrep -x xcodebuild >/dev/null 2>&1 || pgrep -x swift-build >/dev/null 2>&1 \
    || pgrep -f "scripts/release.sh" >/dev/null 2>&1; then
    build_running=true
    note "A build or release is running, so build/, .build and DerivedData are left alone."
fi

# Xcode keeps the open project in memory and gets confused if it disappears.
if $include_project && pgrep -x Xcode >/dev/null 2>&1; then
    include_project=false
    note "Xcode is open, so Waxwane.xcodeproj is left alone."
fi

# A Waxwane launched from DerivedData can't be relaunched once its folder is gone.
if $include_derived_data && pgrep -f "$derived_data_root/Waxwane-.*/Waxwane.app/" >/dev/null 2>&1; then
    include_derived_data=false
    note "A Waxwane built in DerivedData is running, so DerivedData is left alone. Quit it first."
fi
if $noted; then echo; fi

if ! $build_running; then
    build="$project_root/build"
    if $include_releases || [[ ! -d "$build/release" ]]; then
        remove_item "$build"
    elif [[ -d "$build" ]]; then
        # Everything in build/ except release/, then everything in build/release/
        # except the version folders.
        while IFS= read -r -d '' path; do
            remove_item "$path"
        done < <(find "$build" -mindepth 1 -maxdepth 1 ! -name release -print0)
        while IFS= read -r -d '' path; do
            remove_item "$path"
        done < <(find "$build/release" -mindepth 1 -maxdepth 1 \
            ! \( -type d -name '[0-9]*.[0-9]*.[0-9]*' \) -print0)
    fi
    remove_item "$project_root/Packages/WaxwaneKit/.build"
fi

if $include_project; then
    remove_item "$project_root/Waxwane.xcodeproj"
fi

# -print0 keeps paths with spaces intact. .git and the folders handled above are
# skipped; a .DS_Store inside a kept release build still goes.
while IFS= read -r -d '' path; do
    remove_item "$path"
done < <(find "$project_root" \
    \( -name .git -o -name .build -o -name Waxwane.xcodeproj \) -prune -o \
    -type f \( -name .DS_Store -o -name '*.xcuserstate' \) -print0)

if $include_superpowers; then
    remove_item "$project_root/.superpowers"
fi

if $include_derived_data && ! $build_running && [[ -d "$derived_data_root" ]]; then
    while IFS= read -r -d '' path; do
        remove_item "$path"
    done < <(find "$derived_data_root" -mindepth 1 -maxdepth 1 -type d -name 'Waxwane-*' -print0)
fi

echo
if [[ $removed_count -eq 0 ]]; then
    echo "Nothing to clean up."
elif $dry_run; then
    echo "Would free $(human_size "$total_kb") across $removed_count items."
else
    echo "Freed $(human_size "$total_kb") across $removed_count items."
fi
