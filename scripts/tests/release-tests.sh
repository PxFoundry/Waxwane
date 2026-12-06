#!/usr/bin/env bash
#
# Tests for the steps in scripts/release.sh that only run during a real release (notarizing,
# committing, tagging, pushing, publishing) and for the Sparkle key check. They use stand-ins for
# xcrun, gh and generate_keys, and scratch git repositories, so nothing touches Apple, GitHub,
# the Keychain or this repository.
#
#   bash scripts/tests/release-tests.sh

set -uo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# shellcheck source=release.sh disable=SC1091
source "$repo_root/scripts/release.sh"
set +e  # release.sh turns on -e; the tests check exit codes themselves.

passed=0
failed=0
ok() { passed=$((passed + 1)); echo "ok - $1"; }
not_ok() { failed=$((failed + 1)); echo "not ok - $1"; [[ -z "${2:-}" ]] || echo "    ${2//$'\n'/$'\n'    }"; }

# Runs a command in a subshell with -e on, as in release.sh (so `die` and a failing command end
# the subshell, not the tests), and saves its status and output.
run() { output="$( (set -e; "$@") 2>&1)"; status=$?; }

# MARK: Stand-ins

bin="$work/bin"
mkdir -p "$bin"
calls="$work/calls.log"

# xcrun notarytool: `submit` prints $FAKE_SUBMIT_OUT, writes $FAKE_SUBMIT_ERR to stderr and exits
# with $FAKE_SUBMIT_EXIT. Every call is logged.
cat >"$bin/xcrun" <<'EOF'
#!/usr/bin/env bash
echo "xcrun $*" >>"$CALLS"
if [[ "$1 $2" == "notarytool submit" ]]; then
    [[ -n "${FAKE_SUBMIT_ERR:-}" ]] && echo "$FAKE_SUBMIT_ERR" >&2
    printf '%s' "${FAKE_SUBMIT_OUT:-}"
    exit "${FAKE_SUBMIT_EXIT:-0}"
fi
if [[ "$1 $2" == "notarytool log" ]]; then
    echo "{\"issues\": [\"the log for $3\"]}"
fi
EOF

# gh: `auth status` exits $FAKE_GH_AUTH_EXIT, `api` prints $FAKE_GH_PUSH, `release create` exits
# $FAKE_GH_RELEASE_EXIT.
cat >"$bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >>"$CALLS"
case "$1 $2" in
    "auth status") exit "${FAKE_GH_AUTH_EXIT:-0}" ;;
    "api repos/"*) echo "${FAKE_GH_PUSH:-true}" ;;
    "release create") exit "${FAKE_GH_RELEASE_EXIT:-0}" ;;
esac
EOF

# generate_keys -p prints $FAKE_PUBLIC_KEY.
cat >"$bin/generate_keys" <<'EOF'
#!/usr/bin/env bash
echo "generate_keys $*" >>"$CALLS"
[[ -n "${FAKE_PUBLIC_KEY:-}" ]] || exit 1
echo "$FAKE_PUBLIC_KEY"
EOF
chmod +x "$bin"/*

export CALLS="$calls"
export PATH="$bin:$PATH"

reset_fakes() {
    : >"$calls"
    unset FAKE_SUBMIT_OUT FAKE_SUBMIT_ERR FAKE_SUBMIT_EXIT FAKE_GH_AUTH_EXIT FAKE_GH_PUSH \
        FAKE_GH_RELEASE_EXIT FAKE_PUBLIC_KEY
}

# A scratch repository with a project.yml and a bare "origin", checked out on main.
make_repo() {
    local dir="$work/repo-$RANDOM"
    git init --quiet --bare "$dir.git"
    git init --quiet -b main "$dir"
    (
        cd "$dir" || exit 1
        git config user.name "Test"
        git config user.email "test@example.invalid"
        printf 'settings:\n  base:\n    MARKETING_VERSION: %s\n    CURRENT_PROJECT_VERSION: %s\n' "$1" "$2" >project.yml
        git add project.yml
        git commit --quiet -m "Start"
        git remote add origin "$dir.git"
        git push --quiet origin main
    )
    echo "$dir"
}

# MARK: notarize

reset_fakes
export FAKE_SUBMIT_OUT='{"id":"sub-1","status":"Accepted","message":"ok"}'
# shellcheck disable=SC2034 # notarize appends to it
notary_ids=()
run notarize "$work/Waxwane.zip"
if ((status == 0)) && [[ "$output" == *"notarization sub-1: Accepted"* ]]; then
    ok "notarize: an accepted submission passes"
else
    not_ok "notarize: an accepted submission passes" "$output"
fi
if grep -q -- "--timeout" "$calls"; then
    ok "notarize: waits with a time limit"
else
    not_ok "notarize: waits with a time limit" "$(cat "$calls")"
fi

reset_fakes
export FAKE_SUBMIT_OUT='{"id":"sub-2","status":"Invalid","message":"Processing complete"}' FAKE_SUBMIT_EXIT=1
run notarize "$work/Waxwane.zip"
if ((status != 0)) && [[ "$output" == *"sub-2"* && "$output" == *"Apple didn't accept"* ]] \
    && grep -q "notarytool log sub-2" "$calls"; then
    ok "notarize: a rejected submission that exits non-zero shows its ID, log and an error"
else
    not_ok "notarize: a rejected submission that exits non-zero shows its ID, log and an error" "status $status: $output"
fi

reset_fakes
export FAKE_SUBMIT_ERR="Error: HTTP status code: 401. Unable to authenticate." FAKE_SUBMIT_EXIT=69
run notarize "$work/Waxwane.zip"
if ((status != 0)) && [[ "$output" == *"401"* && "$output" == *"release: "* ]]; then
    ok "notarize: a submission that fails outright says so"
else
    not_ok "notarize: a submission that fails outright says so" "status $status: $output"
fi

# MARK: check_sparkle_key

app="$work/Waxwane.app"
mkdir -p "$app/Contents"
plutil -create xml1 "$app/Contents/Info.plist"
plutil -insert SUPublicEDKey -string "app-key" "$app/Contents/Info.plist"

reset_fakes
export FAKE_PUBLIC_KEY="app-key"
run check_sparkle_key "$bin/generate_keys" "$app"
if ((status == 0)); then
    ok "check_sparkle_key: a matching key passes"
else
    not_ok "check_sparkle_key: a matching key passes" "$output"
fi

reset_fakes
export FAKE_PUBLIC_KEY="other-key"
run check_sparkle_key "$bin/generate_keys" "$app"
if ((status != 0)) && [[ "$output" == *"doesn't match"* ]]; then
    ok "check_sparkle_key: a different key fails"
else
    not_ok "check_sparkle_key: a different key fails" "status $status: $output"
fi

reset_fakes
run check_sparkle_key "$bin/generate_keys" "$app"
if ((status != 0)) && [[ "$output" == *"release: "* ]]; then
    ok "check_sparkle_key: no key in the Keychain fails"
else
    not_ok "check_sparkle_key: no key in the Keychain fails" "status $status: $output"
fi

# MARK: check_gh

reset_fakes
run check_gh
if ((status == 0)); then
    ok "check_gh: an account that can push passes"
else
    not_ok "check_gh: an account that can push passes" "$output"
fi

reset_fakes
export FAKE_GH_PUSH=false
run check_gh
if ((status != 0)) && [[ "$output" == *"can't push"* ]]; then
    ok "check_gh: an account that can't push fails"
else
    not_ok "check_gh: an account that can't push fails" "status $status: $output"
fi

# MARK: commit_release

repo="$(make_repo 0.1.0 1)"
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && commit_release 0.1.0 1"
if ((status == 0)) && [[ "$(git -C "$repo" rev-list --count HEAD)" == 1 ]] \
    && [[ "$(git -C "$repo" rev-parse 'v0.1.0^{commit}' 2>/dev/null)" == "$(git -C "$repo" rev-parse HEAD)" ]]; then
    ok "commit_release: a version already in project.yml is tagged without a new commit"
else
    not_ok "commit_release: a version already in project.yml is tagged without a new commit" "status $status: $output"
fi

repo="$(make_repo 0.1.0 1)"
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && commit_release 0.2.0 2"
tagged="$(git -C "$repo" show v0.2.0:project.yml 2>/dev/null)"
if ((status == 0)) && [[ "$(git -C "$repo" log -1 --format=%s)" == "Release 0.2.0" ]] \
    && [[ "$tagged" == *"MARKETING_VERSION: 0.2.0"* && "$tagged" == *"CURRENT_PROJECT_VERSION: 2"* ]]; then
    ok "commit_release: a new version is committed and tagged"
else
    not_ok "commit_release: a new version is committed and tagged" "status $status: $output"
fi

repo="$(make_repo 0.1.0 1)"
sed -i '' '/CURRENT_PROJECT_VERSION/d' "$repo/project.yml"
git -C "$repo" commit --quiet -am "Drop the build number"
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && commit_release 0.2.0 2"
if ((status != 0)) && [[ "$output" == *"release: "* ]] && ! git -C "$repo" rev-parse -q --verify refs/tags/v0.2.0 >/dev/null \
    && [[ -z "$(git -C "$repo" status --porcelain)" ]]; then
    ok "commit_release: a project.yml it can't update fails before tagging and is left as it was"
else
    not_ok "commit_release: a project.yml it can't update fails before tagging and is left as it was" "status $status: $output"
fi

# MARK: push_release

repo="$(make_repo 0.1.0 1)"
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && commit_release 0.2.0 2 && push_release 0.2.0"
if ((status == 0)) && git -C "$repo" ls-remote --exit-code origin refs/tags/v0.2.0 >/dev/null \
    && [[ "$(git -C "$repo" ls-remote origin refs/heads/main | cut -f1)" == "$(git -C "$repo" rev-parse HEAD)" ]]; then
    ok "push_release: pushes main and the tag"
else
    not_ok "push_release: pushes main and the tag" "status $status: $output"
fi

repo="$(make_repo 0.1.0 1)"
# Someone else pushes to main while the release is notarizing.
other="$work/other-$RANDOM"
git clone --quiet "$repo.git" "$other"
git -C "$other" -c user.name=Other -c user.email=o@example.invalid commit --quiet --allow-empty -m "Elsewhere"
git -C "$other" push --quiet origin main
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && commit_release 0.2.0 2 && push_release 0.2.0"
if ((status != 0)) && ! git -C "$repo" ls-remote --exit-code origin refs/tags/v0.2.0 >/dev/null \
    && [[ "$output" == *"git tag -d v0.2.0 && git reset --hard HEAD~1"* ]]; then
    ok "push_release: a rejected push sends neither main nor the tag, and says how to undo"
else
    not_ok "push_release: a rejected push sends neither main nor the tag, and says how to undo" "status $status: $output"
fi

# MARK: publish_github

reset_fakes
export FAKE_GH_RELEASE_EXIT=1
run publish_github 0.2.0 "$work/Waxwane 0.2.0.dmg" "$work/appcast.xml" "$work/notes.md"
if ((status != 0)) && [[ "$output" == *"gh release create v0.2.0"* && "$output" == *"Waxwane\\ 0.2.0.dmg"* ]]; then
    ok "publish_github: a failed release prints the command that finishes it"
else
    not_ok "publish_github: a failed release prints the command that finishes it" "status $status: $output"
fi

# MARK: next_build

repo="$(make_repo 0.1.0 1)"
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && next_build '' '' true"
if ((status == 0)) && [[ "$output" == "1" ]]; then
    ok "next_build: the first release is build 1"
else
    not_ok "next_build: the first release is build 1" "status $status: $output"
fi

repo="$(make_repo 0.1.0 3)"
git -C "$repo" tag -a v0.1.0 -m "Waxwane 0.1.0"
run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && next_build v0.1.0 '' true"
if ((status == 0)) && [[ "$output" == "4" ]]; then
    ok "next_build: the next release is one more than the latest release's build"
else
    not_ok "next_build: the next release is one more than the latest release's build" "status $status: $output"
fi

run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && next_build v0.1.0 3 true"
if ((status != 0)) && [[ "$output" == *"release: "* && "$output" != *$'\n'3 ]]; then
    ok "next_build: a real release refuses a --build that isn't higher than the latest release's"
else
    not_ok "next_build: a real release refuses a --build that isn't higher than the latest release's" "status $status: $output"
fi

run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && next_build v0.1.0 5 true"
if ((status == 0)) && [[ "$output" == "5" ]]; then
    ok "next_build: a real release takes a higher --build"
else
    not_ok "next_build: a real release takes a higher --build" "status $status: $output"
fi

run bash -c "cd '$repo' && source '$repo_root/scripts/release.sh' && next_build v0.1.0 2 false"
if ((status == 0)) && [[ "$output" == "2" ]]; then
    ok "next_build: a dry run takes any --build"
else
    not_ok "next_build: a dry run takes any --build" "status $status: $output"
fi

# MARK: confirm_publish

run confirm_publish 0.2.0 build/release/0.2.0 <<<"y"
if ((status == 0)); then
    ok "confirm_publish: y publishes"
else
    not_ok "confirm_publish: y publishes" "status $status: $output"
fi

run confirm_publish 0.2.0 build/release/0.2.0 <<<"n"
if ((status != 0)) && [[ "$output" == *"Not published. The build is in build/release/0.2.0."* ]]; then
    ok "confirm_publish: anything else stops and says so"
else
    not_ok "confirm_publish: anything else stops and says so" "status $status: $output"
fi

run confirm_publish 0.2.0 build/release/0.2.0 </dev/null
if ((status != 0)) && [[ "$output" == *"Not published"* ]]; then
    ok "confirm_publish: no answer at all (no terminal) stops and says so"
else
    not_ok "confirm_publish: no answer at all (no terminal) stops and says so" "status $status: $output"
fi

echo
echo "$passed passed, $failed failed"
((failed == 0))
