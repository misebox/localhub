#!/usr/bin/env bash
# End-to-end test: run an lh binary against throwaway git repositories.
# Usage: scripts/e2e.sh <path-to-lh>   (or: zig build e2e)
#
# The repositories are created under .zig-cache/e2e/ in this repository, not
# under /tmp: lh hook safe-rm allows deleting anything under /tmp, so a work
# directory there would hide "outside the allowed directories" failures.
# Nothing here touches /tmp; the /tmp cases are in scripts/e2e-isolated.sh.
# The work directory is deleted at the end unless E2E_KEEP=1.

set -uo pipefail

lh=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
[ -x "$lh" ] || { echo "usage: $0 <path-to-lh>" >&2; exit 1; }

scripts=$(cd "$(dirname "$0")" && pwd -P)
root=$(dirname "$scripts")
# E2E_DIR: where to create the work directory (the Docker run sets it).
e2e_dir=${E2E_DIR:-$root/.zig-cache/e2e}
mkdir -p "$e2e_dir" || exit 1
e2e_dir=$(cd "$e2e_dir" && pwd -P) || exit 1
work=$(mktemp -d "$e2e_dir/run.XXXXXX") || exit 1
case "$work" in
    "$e2e_dir"/run.?*) ;;
    *) echo "unexpected work directory: '$work'" >&2; exit 1 ;;
esac
out="$work/out"
# The `lh serve` started by the tests, stopped on exit whatever happens.
serve_pid=
stop_serve() {
    [ -n "$serve_pid" ] || return 0
    kill "$serve_pid" 2>/dev/null
    wait "$serve_pid" 2>/dev/null
    serve_pid=
}
if [ "${E2E_KEEP:-}" = "1" ]; then
    echo "Keeping $work"
    trap 'stop_serve' EXIT
else
    trap 'stop_serve; rm -rf "$work"' EXIT
fi
# Keep git and lh from finding this repository above the test repositories.
export GIT_CEILING_DIRECTORIES="$e2e_dir"
d=$e2e_dir
while [ "$d" != "/" ]; do
    [ -e "$d/.localhub" ] && { echo "e2e needs no .localhub/ above it: $d/.localhub" >&2; exit 1; }
    d=$(dirname "$d")
done
case "$(cd "$work" && pwd -P)/" in
    "$(cd /tmp && pwd -P)"/*) echo "the work directory must not be under /tmp: $work" >&2; exit 1 ;;
esac

# Hook scripts run `lh` from PATH: make that the binary under test.
mkdir -p "$work/bin"
ln -s "$lh" "$work/bin/lh"
export PATH="$work/bin:$PATH"
unset CLAUDE_CODE_SESSION_ID
# The global config and the state of lh serve, away from the user's own.
export XDG_CONFIG_HOME="$work/xdg-config" XDG_STATE_HOME="$work/xdg-state"
# Where `lh claude install --global` writes, instead of ~/.claude.
export CLAUDE_CONFIG_DIR="$work/claude-config"

passed=0
fail() {
    echo "FAIL: $*" >&2
    [ -f "$out" ] && sed 's/^/  | /' "$out" >&2
    exit 1
}
# E2E_VERBOSE=1: print every check with its command and output.
show() {
    [ "${E2E_VERBOSE:-}" = "1" ] || return 0
    local kind=$1
    shift
    echo "PASS [$kind] $*  (in $(pwd -P))"
    sed 's/^/     | /' "$out"
}
# Run a command; it must succeed.
ok() { "$@" >"$out" 2>&1 || fail "expected success: $*"; passed=$((passed + 1)); show "succeeds" "$@"; }
# Run a command; it must fail.
ng() { if "$@" >"$out" 2>&1; then fail "expected failure: $*"; fi; passed=$((passed + 1)); show "fails as expected" "$@"; }
# The last output contains the text.
has() { grep -qF -- "$1" "$out" || fail "output lacks: $1"; }
lacks() { if grep -qF -- "$1" "$out"; then fail "output has: $1"; fi; }
# The last output is JSON and contains the text. The image has sqlite3, not jq.
has_json() {
    [ "$(sqlite3 :memory: "SELECT json_valid(CAST(readfile('$out') AS TEXT))")" = 1 ] || fail "output is not JSON"
    has "$1"
}
# A file contains the text.
contains() { grep -qF -- "$2" "$1" 2>/dev/null || fail "$1 lacks: $2"; }
exists() { [ -e "$1" ] || fail "missing: $1"; }
absent() { [ ! -e "$1" ] || fail "should not exist: $1"; }
clean() { [ -z "$(git status --porcelain)" ] || { git status --short >"$out"; fail "git status is not clean"; }; }

new_repo() {
    mkdir -p "$work/$1"
    cd "$work/$1" || exit 1
    git init -q -b main
    git config user.email user@example.com
    git config user.name e2e
    echo a >a.txt
    git add a.txt
    git commit -qm init
}

# A line as each part starts, so a log shows how far the tests are.
part() { echo "e2e: $1 ($passed checks passed, ${SECONDS}s)"; }

deny_json() {
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$1" | "$lh" hook check-deny
}

# ── init ──────────────────────────────────────────────────────────────
part init
mkdir -p "$work/nogit" && cd "$work/nogit" || exit 1
ng "$lh" init
has "not a git repository"

new_repo p1
ng "$lh" status
has "not a localhub project"

# --help anywhere shows help and runs nothing.
for cmd in init update uninstall issue "issue show" "issue edit" "issue close" "issue reopen" "issue delete" "issue history" \
    pr "pr show" "pr edit" "pr close" comment "comment add" "comment reply" "comment edit" "comment delete" "comment resolve" \
    "comment unresolve" "comment react" attach agent "agent ask" "agent wait" memory policy template desk label status settings config guide \
    claude "claude install" "claude uninstall" hook "hook generate" "hook safe-rm" "hook check-deny" "hook track" "hook flush" \
    "hook ask-watch" "hook session-start" "hook log-permission" "hook run-job" show edit delete history close reopen; do
    # shellcheck disable=SC2086 # a command and its verb
    ok "$lh" $cmd --help
    has "Usage: lh $cmd"
done
# The older forms show the help of the command they stand for.
ok "$lh" reply --help
has "Usage: lh comment reply"
ok "$lh" proposal --help
has "Usage: lh pr"
ok "$lh" init -h
ok "$lh" issue create "x" --help
ok "$lh" hook safe-rm a.txt --help
ok "$lh" help init
has "Usage: lh init"
ok "$lh" help issue show
has "Usage: lh issue show"
ok "$lh" help install-claude
has "Usage: lh claude install"
ok "$lh" --help
has "Typical flow:"
ok "$lh" --version
has "lh "
ok "$lh" guide
has "## setup:"
has "## remove:"
ok "$lh" guide work
has "lh issue start 1"
lacks "## plan:"
ok "$lh" guide tips
has "## tips:"
has "lh attach"
ng "$lh" guide nope
has "topics: setup"
absent .localhub
exists a.txt
ng "$lh" init --force
has "unknown option"
ok "$lh" init --dry-run
has "Dry run"
has "create     .localhub/config"
has "create     .localhub/.gitignore"
has "create     .localhub/templates/proposal.md"
absent .localhub
ng "$lh" init a b
absent .localhub

# init writes only .localhub/, which keeps itself out of git. The branch checked out
# does not become the base branch.
git switch -q -c topic
ok "$lh" init
has "Base branch: main"
has "Set these up first; the rest of the work goes smoother:"
has "lh trigger add <name> ...     run commands on proposals and merges"
grep -qxF "base_branch = " .localhub/config || fail "init wrote a base_branch"
git switch -q main
has "lh claude install --global"
exists .localhub/config
[ "$(cat .localhub/.gitignore)" = "*" ] || fail ".localhub/.gitignore is not *"
absent .claude
absent CLAUDE.local.md
if grep -qF localhub .git/info/exclude 2>/dev/null; then fail "init wrote .git/info/exclude"; fi
clean
ng "$lh" init
has "already a localhub project"

ok "$lh" update --dry-run
has "Dry run"
lacks "create"
ok "$lh" update
has "lh claude install --global"
lacks ".localhub/config"
printf 'cache/\n' >.localhub/.gitignore
ok "$lh" update
has "update     .localhub/.gitignore"
[ "$(cat .localhub/.gitignore)" = "*" ] || fail "update did not write .localhub/.gitignore"
clean

# init writes the default proposal template; update writes it only when it is missing.
contains .localhub/templates/proposal.md "## What"
ok "$lh" template proposal
has "## Tests"
ok "$lh" template proposal --json
has_json '"body":"## What\n'
ok "$lh" template set proposal "## Summary"
ok "$lh" update
lacks "templates"
ok "$lh" template proposal
has "## Summary"
lacks "## What"
mv .localhub/templates/proposal.md "$work/proposal.md"
ok "$lh" template proposal
has "## What"
ok "$lh" update --dry-run
has "create     .localhub/templates/proposal.md"
absent .localhub/templates/proposal.md
ok "$lh" update
contains .localhub/templates/proposal.md "## What"
ok "$lh" template set proposal --file "$work/proposal.md"
has "Saved the proposal template"
contains .localhub/templates/proposal.md "## Summary"
ng "$lh" template
ng "$lh" template issue
has "unknown template: issue"
ng "$lh" template set proposal
ng "$lh" template set proposal --file

# update records the version of lh that ran it.
cp .localhub/config "$work/config"
grep -v '^version = ' "$work/config" >.localhub/config
echo "version = 0.0.1" >>.localhub/config
ok "$lh" update --dry-run
has "update     .localhub/config (version 0.0.1 -> "
contains .localhub/config "version = 0.0.1"
ok "$lh" update
ok "$lh" config get version
lacks "0.0.1"

# update replaces a name that is not valid UTF-8, and keeps any other name.
cp .localhub/config "$work/config"
grep -v '^repository_name = ' "$work/config" >.localhub/config
printf 'repository_name = \252\252\252\n' >>.localhub/config
ok "$lh" update --dry-run
has "update     .localhub/config (broken repository_name -> $(basename "$PWD"))"
ok "$lh" update
ok "$lh" config get repository_name
has "$(basename "$PWD")"
ok "$lh" config set repository_name "別の名前"
ok "$lh" update
lacks ".localhub/config"
ok "$lh" config get repository_name
has "別の名前"
cp "$work/config" .localhub/config

for name in claude projects items migrate serve commands ask desk; do
    part "$name"
    . "$scripts/e2e-$name.sh"
done

# ── memory ────────────────────────────────────────────────────────────
part "memory, config, settings, hooks, status, uninstall"
ok "$lh" memory add 'use "quotes" and \ backslash' --context zig
has "Added pattern p001"
ok "$lh" memory search QUOTES
has 'p001 [zig] use "quotes" and \ backslash'
ok "$lh" memory edit p001 --pattern "use single quotes" --context shell
has "Edited pattern p001: use single quotes [shell]"
ok "$lh" memory search single
has 'p001 [shell] use single quotes'
ok "$lh" memory search SHELL --json
has '{"patterns":[{"id":"p001","context":"shell","pattern":"use single quotes","addedOn":"'
ok "$lh" memory list --json
has '{"patterns":[{"id":"p001","context":"shell","pattern":"use single quotes","addedOn":"'
ng "$lh" memory edit p001 --pattern " "
has "the pattern is empty"
ng "$lh" memory edit p009 --context x
has "pattern p009 not found"
ng "$lh" memory edit p001
ok "$lh" memory forget p001
ng "$lh" memory forget p001
ok "$lh" memory search quotes
has "No matching patterns."

# ── config ────────────────────────────────────────────────────────────
ok "$lh" config get base_branch
[ "$(cat "$out")" = "" ] || fail "base_branch is not empty after init"
ng "$lh" config set base_branch nope
has "does not exist"
git branch develop main
ok "$lh" config set base_branch develop
ok "$lh" config get
has "base_branch = develop"
ng "$lh" config set version 9
ng "$lh" config set require_resolved maybe
ng "$lh" config set nokey 1
ok "$lh" config set base_branch main
ok "$lh" config get --json
has_json '"baseBranch":"main","requireResolved":'
ok "$lh" config get base_branch --json
has_json '{"baseBranch":"main"}'

# ── settings ──────────────────────────────────────────────────────────
ok "$lh" policy set ""
ok "$lh" policy --json
has_json '{"body":"","bodyHtml":'
ok "$lh" settings
headings=$(grep -E '^(Policy|Proposal template|Memory|Commands|Triggers|Labels|General):$' "$out" | tr '\n' ' ')
[ "$headings" = "Policy: Proposal template: Memory: Commands: Triggers: Labels: General: " ] || fail "settings headings: $headings"
has "No policy."
has "base_branch = main"
ok "$lh" settings --json
has_json '"memory":{"total":'
has '"commands":{"commands":['
has '"templates":{"proposal":{"body":'
has '"config":{"repositoryName":'
ng "$lh" settings extra

# ── check-deny ────────────────────────────────────────────────────────
ok deny_json '"git -C . reset --hard"'
has '"permissionDecision":"deny"'
ok deny_json '"git commit -m \"rm -rf is denied\""'
lacks "deny"
printf 'not json' | "$lh" hook check-deny >"$out" 2>&1
has '"permissionDecision":"deny"'
ok deny_json '"rm -rf build"'
has 'rm -r は禁止 (lh hook safe-rm を使用してください)'

# ── log-permission ────────────────────────────────────────────────────
printf '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}' | "$lh" hook log-permission
contains .localhub/permission.log "Bash(git:*) | git push origin main"
printf 'not json' | "$lh" hook log-permission >"$out" 2>&1 || fail "log-permission must not fail on bad input"

# ── session-start ─────────────────────────────────────────────────────
here=$(pwd -P)
ok "$lh" policy set "Write tests first."
mkdir -p "$work/elsewhere"
cd "$work/elsewhere" || exit 1
# The project is found from the cwd in the input, not from where lh runs.
printf '{"hook_event_name":"SessionStart","source":"startup","cwd":"%s/.localhub"}' "$here" >"$work/input"
ok sh -c '"$0" hook session-start <"$1"' "$lh" "$work/input"
has '"hookEventName":"SessionStart"'
has 'lh hook ask-watch:'
has 'lh agent wait'
has 'lh guide tips'
has 'Write tests first.'
lacks 'lh policy` で読む'
cd "$here" || exit 1
# A policy too long for Claude Code is cut, with a note.
yes ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ | head -n 400 >"$work/policy.md"
ok "$lh" policy set --file "$work/policy.md"
# The older hook name still works.
printf '{"cwd":"%s"}' "$here" | "$lh" session-start >"$out" 2>&1 || fail "session-start failed"
has 'lh policy` で読む'
zs=$(tr -cd Z <"$out" | wc -c | tr -d ' ')
[ "$zs" -gt 5000 ] && [ "$zs" -lt 10000 ] || fail "the policy is cut to $zs characters"
ok "$lh" policy set ""

# Outside a localhub project every hook does nothing.
cd "$work/elsewhere" || exit 1
for hook in session-start track flush check-deny log-permission ask-watch; do
    printf '{"session_id":"s","hook_event_name":"PostToolUse","cwd":"%s","tool_name":"Bash","tool_input":{"command":"git reset --hard","file_path":"%s/a"}}' \
        "$work/elsewhere" "$work/elsewhere" >"$work/input"
    ok sh -c '"$0" hook "$1" <"$2"' "$lh" "$hook" "$work/input"
    [ ! -s "$out" ] || fail "$hook printed something outside a project"
done
absent .localhub
cd "$here" || exit 1

# ── status ────────────────────────────────────────────────────────────
ok "$lh" status
has "Base branch: main"
has "Issues: 3 open (0 blocked), 2 closed"
has "Proposals: 0 open (0 draft), 10 closed (4 merged)"
has "Second"
ok "$lh" status --json
has_json '"issues":{"open":3,"blocked":0,"closed":2},"proposals":{"open":0,"draft":0,"closed":10,"merged":4}'

# ── uninstall ─────────────────────────────────────────────────────────
ok "$lh" uninstall --dry-run
has "Dry run"
ok "$lh" uninstall
has "Kept .localhub/"
exists .localhub/lh.db
clean
# --purge does not delete worktrees.
git worktree add -q .localhub/worktrees/w -b purge-test
ng "$lh" uninstall --purge
has "git worktree remove"
exists .localhub/lh.db
git worktree remove .localhub/worktrees/w
git branch -q -d purge-test
ok "$lh" uninstall --purge
absent .localhub
clean

# ── safe-rm ───────────────────────────────────────────────────────────
part safe-rm
# Every refusal must leave all files unchanged, and every deletion must remove
# exactly the expected path. Only paths inside $work are passed to safe-rm;
# cases involving /tmp or system files are in scripts/e2e-isolated.sh, which
# runs them in a throwaway container.
sr="$work/sr"
mkdir -p "$sr/proj/build/x" "$sr/proj/gen/out" "$sr/proj/nested/deep" "$sr/proj/keep" \
    "$sr/proj/.git/objects" "$sr/proj/.localhub/files" "$sr/proj/sub/.git" "$sr/outside/data"
echo keep >"$sr/outside/data/keep.txt"
echo keep >"$sr/proj/keep/file.txt"
ln -s ../outside "$sr/proj/link-out"
ln -s "$sr/outside/data/keep.txt" "$sr/proj/link-file"

# Every path under the test tree, symlinks listed but not followed.
snapshot() {
    local d
    d=$(cd "$sr" && pwd -P)
    (cd "$d" && find . | LC_ALL=C sort | sed "s|^|$d:|")
}

# refused <path>...: safe-rm fails and nothing changes anywhere.
refused() {
    local before after
    before=$(snapshot)
    ng "$lh" hook safe-rm "$@"
    after=$(snapshot)
    [ "$before" = "$after" ] || fail "safe-rm $* changed files"
    if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: no file changed)"; fi
}

# deleted <path> <absolute path expected to go>: exactly that path is removed.
deleted() {
    local before after expected
    before=$(snapshot)
    ok "$lh" hook safe-rm "$1"
    has "deleted: $2"
    expected=$(printf '%s\n' "$before" | awk -v base="$(dirname "$2")" -v name="$(basename "$2")" '
        { split($0, a, ":"); dir = a[1]; rel = substr($0, length(dir) + 2) }
        { full = dir substr(rel, 2) }
        full != base "/" name && index(full, base "/" name "/") != 1')
    after=$(snapshot)
    [ "$expected" = "$after" ] || fail "safe-rm $1 changed more or less than $2"
    if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: only $2 was removed)"; fi
}

cd "$sr/proj" || exit 1
proj=$(pwd -P)
outside=$(cd "$sr/outside" && pwd -P)

# The current directory, its parents and anything outside are refused.
refused .
refused ..
refused ../proj
refused nested/..
refused nested/../..
refused ../outside
refused ../outside/data/keep.txt
refused "$outside/data"
has "outside the current directory and /tmp"
refused link-out/data
refused link-out/data/keep.txt
refused missing-file
# .git and .localhub at any depth.
refused .git
refused .git/objects
refused sub/.git
refused .localhub/files
refused ../proj/.git
cd nested || exit 1
refused ..
has "resolved: $proj"
has "current directory or contains it"
refused ../../proj
refused ../.localhub
cd "$proj" || exit 1

# Allowed: inside the current directory, judged after resolving.
deleted build "$proj/build"
deleted gen/out/.. "$proj/gen"
deleted nested/deep/ "$proj/nested/deep"
# A symlink is removed itself; what it points to stays.
deleted link-out "$proj/link-out"
deleted link-file "$proj/link-file"
contains "$outside/data/keep.txt" keep

# One refused path among several: the others are still deleted, exit code 1.
mkdir -p build2
ng "$lh" hook safe-rm build2 ../outside
has "[lh hook safe-rm] "
absent build2
exists "$outside/data/keep.txt"

echo "e2e: $passed checks passed"
