#!/usr/bin/env bash
# End-to-end test: run an lh binary against throwaway git repositories.
# Usage: scripts/e2e.sh <path-to-lh>   (or: zig build e2e)
#
# The repositories are created under .zig-cache/e2e/ in this repository, not
# under /tmp: lh safe-rm allows deleting anything under /tmp, so a work
# directory there would hide "outside the allowed directories" failures.
# Nothing here touches /tmp; the /tmp cases are in scripts/e2e-isolated.sh.
# The work directory is deleted at the end unless E2E_KEEP=1.

set -uo pipefail

lh=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
[ -x "$lh" ] || { echo "usage: $0 <path-to-lh>" >&2; exit 1; }

root=$(cd "$(dirname "$0")/.." && pwd -P)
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

deny_json() {
    printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$1" | "$lh" check-deny
}

# ── init ──────────────────────────────────────────────────────────────
mkdir -p "$work/nogit" && cd "$work/nogit" || exit 1
ng "$lh" init
has "not a git repository"

new_repo p1
ng "$lh" status
has "not a localhub project"

# --help anywhere shows help and runs nothing.
for cmd in init update uninstall issue review memory status config guide generate safe-rm check-deny track flush review-watch; do
    ok "$lh" "$cmd" --help
    has "Usage: lh $cmd"
done
ok "$lh" init -h
ok "$lh" issue create "x" --help
ok "$lh" safe-rm a.txt --help
ok "$lh" help init
has "Usage: lh init"
ok "$lh" --help
has "Typical flow:"
ok "$lh" guide
has "## setup:"
has "## remove:"
ok "$lh" guide work
has "lh issue start 1"
lacks "## plan:"
ng "$lh" guide nope
has "topics: setup"
absent .localhub
exists a.txt
ng "$lh" init --force
has "unknown option"
ok "$lh" init --dry-run
has "Dry run"
has "base_branch = main"
has "create     .claude/settings.local.json"
absent .localhub
absent CLAUDE.local.md
absent .claude
ng "$lh" init a b
absent .localhub

ok "$lh" init
has "Base branch: main"
exists .localhub/config
exists CLAUDE.local.md
exists .claude/settings.local.json
exists .claude/commands/lh-work.md
[ -x .localhub/hooks/check-deny.sh ] || fail "check-deny.sh is not executable"
clean
ng "$lh" init
has "already a localhub project"

ok "$lh" update --dry-run
has "Dry run"
lacks "create"
ok "$lh" update
has "unchanged  .claude/commands/lh-work.md"
lacks ".localhub/config"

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

# An edited command is kept; the new version goes next to it.
echo "my note" >>.claude/commands/lh-work.md
ok "$lh" update
has "keep       .claude/commands/lh-work.md"
exists .claude/commands/lh-work.md.lh-new
contains .claude/commands/lh-work.md "my note"
clean

# The localhub section of CLAUDE.local.md: an old version lh wrote is replaced,
# your notes around it stay, and an edited section is kept.
cp CLAUDE.local.md "$work/section.md"
old_section=$'## localhub\n\nold text'
printf '# My notes\n\n%s\n\n## Mine\nkeep me\n' "$old_section" >CLAUDE.local.md
if command -v sha256sum >/dev/null 2>&1; then sha256=(sha256sum); else sha256=(shasum -a 256); fi
old_hash=$(printf '%s' "$old_section" | "${sha256[@]}" | cut -d' ' -f1)
grep -v 'CLAUDE.local.md#localhub' .localhub/installed-files >"$work/record"
echo "$old_hash CLAUDE.local.md#localhub" >>"$work/record"
cp "$work/record" .localhub/installed-files
ok "$lh" update
has "update     CLAUDE.local.md"
lacks "old text"
contains CLAUDE.local.md "# My notes"
contains CLAUDE.local.md "keep me"
contains CLAUDE.local.md "lh issue create"
if grep -qF "old text" CLAUDE.local.md; then fail "old section left in CLAUDE.local.md"; fi
ok "$lh" update
has "unchanged  CLAUDE.local.md"

printf '## localhub\n\nmy own words\n' >CLAUDE.local.md
ok "$lh" update
has "keep       CLAUDE.local.md"
contains CLAUDE.local.md "my own words"
contains CLAUDE.local.md.lh-new "lh issue create"
clean
cp "$work/section.md" CLAUDE.local.md

# ── issues ────────────────────────────────────────────────────────────
ok "$lh" issue create "Add login page" --body "Login form"
has "Created issue #001: Add login page"
[ "$(git branch --show-current)" = "main" ] || fail "issue create must not switch branches"
contains .localhub/issues/open/001-add-login-page.md "branch:"

ok "$lh" issue start 1
has "Created branch feature/issue-001-add-login-page from main"
[ "$(git branch --show-current)" = "feature/issue-001-add-login-page" ] || fail "not on the issue branch"
contains .localhub/issues/open/001-add-login-page.md "base: main"
contains .localhub/issues/open/001-add-login-page.md "branch: feature/issue-001-add-login-page"
echo login >login.txt && git add login.txt && git commit -qm login

# --file: "# Title" then the body; the path is relative to where lh runs.
mkdir -p docs && printf '\n# Second\n\nFrom a file\n' >docs/second.md
cd docs || exit 1
ok "$lh" issue create --file second.md --depends 1
cd .. || exit 1
has "Created issue #002: Second"
has "Depends on: 001"
contains .localhub/issues/open/002-second.md "From a file"
ok "$lh" issue list
has "#002  open    Second  (waits for #001)"
ng "$lh" issue start 2
has "waits for #001"
ng "$lh" issue create "Bad" --depends 99
has "not found"
ng "$lh" issue create --file docs/second.md "title too"
printf 'no heading\n' >docs/bad.md
ng "$lh" issue import docs/second.md docs/bad.md
has "nothing was imported"
absent .localhub/issues/open/003-second.md
mv docs "$work/"

echo dirty >>a.txt
ok "$lh" issue create "Third"
ng "$lh" issue start 3
has "commit or stash"
git stash -q
ng "$lh" issue start 3 --from nope
has "does not exist"
ng "$lh" issue create $'two\nlines'

ok "$lh" issue list
has "#001  open    Add login page"
has "#002  open    Second  (waits for #001)"
has "#003  open    Third"

ok "$lh" issue comment 1 "progress"
contains .localhub/issues/open/001-add-login-page.md "progress"

ok "$lh" issue block 2 "waiting"
contains .localhub/issues/blocked/002-second.md "status: blocked"
ok "$lh" issue unblock 2
contains .localhub/issues/open/002-second.md "status: open"
ng "$lh" issue show 99

# Project commands work from a subdirectory.
mkdir -p sub/dir && cd sub/dir || exit 1
ok "$lh" issue show 1
has "Add login page"
cd ../.. || exit 1
absent sub/dir/.localhub

# ── reviews ───────────────────────────────────────────────────────────
git switch -q feature/issue-001-add-login-page
echo more >>login.txt
echo new >new-file.txt
ok "$lh" review start --issue 1
has "changes since main"
has "Not in the diff"
has "  new-file.txt"
mv new-file.txt "$work/"
ok "$lh" review diff 1
has "+login"
has "+more"

ng "$lh" review add 1 ../../x "escape"
ng "$lh" review add 1 summary "reserved"
ok "$lh" review add 1 security "looks fine"
ok "$lh" review add 1 security "<b>check</b> this" --at login.txt:2
ok "$lh" review add 1 style "elsewhere" --at other.txt:1
has "other.txt is not in the diff"
ng "$lh" review add 1 style "bad line" --at login.txt:0
ng "$lh" review add 1 style "outside" --at ../x.txt:1
ok "$lh" review show 1
has "== General =="
has ">> [security.1] looks fine"
has "    2 + more"
has ">> [security.2] <b>check</b> this"
has "== Not in the diff =="
has ">> [style.1] other.txt:1  elsewhere"
# ── lh serve ──────────────────────────────────────────────────────────
ng "$lh" review show 1 --web --no-open
has "lh serve is not running"
ng "$lh" status --no-open
start_serve() {
    "$lh" serve --no-open "$@" >"$work/serve.log" 2>&1 &
    serve_pid=$!
    for _ in $(seq 50); do
        "$lh" status --web --no-open >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    fail "lh serve did not start: $(cat "$work/serve.log")"
}
start_serve
ok "$lh" status --web --no-open
has "http://127.0.0.1:"
ng "$lh" serve --no-open
has "already running"
# Fetch a path of the running server into $out: get <path> [<cookie> [<host>]].
# The cookie is the server's token unless given ("" for none).
get() {
    local port token
    read -r port token _ <.localhub/tmp/serve
    local cookie="${2-lh_$port=$token}"
    exec 3<>"/dev/tcp/127.0.0.1/$port" || fail "cannot connect to lh serve"
    printf 'GET %s HTTP/1.1\r\nHost: %s\r\nCookie: %s\r\nConnection: close\r\n\r\n' "$1" "${3:-127.0.0.1:$port}" "$cookie" >&3
    cat <&3 >"$out"
    exec 3<&-
    passed=$((passed + 1))
}
read -r port token _ <.localhub/tmp/serve
get /reviews/1
has "HTTP/1.1 200"
has "referrer-policy: same-origin"
has "&lt;b&gt;check&lt;/b&gt; this"
has '<details id="f0" class="file" open>'
has '<a class="brand" href="/"><span class="mark"></span>LocalHub</a>'
has 'fetch("/_state"'
get /reviews
has 'href="/reviews/1"'
# The review's files as a tree, and every file of its commit on another page.
get /reviews/1
has '<div class="tree scroll">'
has '<a href="/reviews/1/files">All files of the branch</a>'
get /reviews/1/files
has "HTTP/1.1 200"
has '<li class="f changed"><a href="/reviews/1#f0">'
get /reviews/999/files
has "HTTP/1.1 404"
get /issues/001
has "Add login page"
get /issues/
has 'href="/issues/1"'
get /
has "<h1>Overview</h1>"
has 'href="/issues?status=open"'
has 'href="/reviews?state=active"'
# Lists: filters and pages are in the query.
get "/issues?status=all&q=LOGIN"
has '<a class="tab on" href="/issues?status=all&amp;q=LOGIN">'
has "Add login page"
get "/issues?status=all&q=no+such+title"
has "None."
has "Page 1 of 1 &middot; 0 issues"
get "/issues?status=all&per_page=1&page=2&sort=updated&dir=asc"
has "Page 2 of"
has 'href="/issues?status=all&amp;sort=updated&amp;dir=asc&amp;per_page=1">&larr; Previous</a>'
has '<th aria-sort="ascending"><a href="/issues?status=all&amp;sort=updated&amp;dir=desc&amp;per_page=1">Last updated</a></th>'
get "/reviews?state=all&verdict=none&issue=1"
has 'href="/reviews/1"'
get "/reviews?state=done"
lacks 'href="/reviews/1"'
get /issues/999
has "HTTP/1.1 404"
# Without the token's cookie, nothing is shown.
get / ""
has "HTTP/1.1 401"
lacks "Overview"
get / "lh_$port=wrong"
has "HTTP/1.1 401"
# A page whose host name points at 127.0.0.1 is refused.
get / "lh_$port=$token" "evil.example:$port"
has "HTTP/1.1 403"
# /auth/<token> sets the cookie and goes on to the page.
get "/auth/$token?next=/issues/1" ""
has "HTTP/1.1 303"
has "location: /issues/1"
has "set-cookie: lh_$port=$token; Path=/; HttpOnly; SameSite=Strict"
get "/auth/wrong?next=/issues/1" ""
has "HTTP/1.1 404"
get "/auth/$token?next=//evil.example" ""
has "HTTP/1.1 404"
# The state changes when an issue does, so open pages reload.
get /_state
before=$(tail -n 1 "$out")
ok "$lh" issue comment 1 "seen in the browser"
get /_state
[ "$(tail -n 1 "$out")" != "$before" ] || fail "_state did not change after an issue changed"
get /issues/1
has "seen in the browser"
ok "$lh" issue show 1 --web --no-open
has "/auth/$token?next=/issues/1"
ok "$lh" review list --web --no-open
has "?next=/reviews"
stop_serve
# --no-auth asks for no token.
start_serve --no-auth
grep -q "every user of this machine" "$work/serve.log" || fail "--no-auth did not warn"
get /issues/1 ""
has "HTTP/1.1 200"
ok "$lh" issue show 1 --web --no-open
has "http://127.0.0.1:$port/issues/1"
lacks "auth"
stop_serve
ng "$lh" status --web --no-open
git status --porcelain >"$out"
lacks ".localhub"
ok "$lh" review diff 1
has "+more"
lacks "$(printf '\033')"
ng "$lh" review verdict 1 maybe
ok "$lh" review verdict 1 approve
exists .localhub/reviews/done/001/security.md
ok "$lh" review list
has "#001  done"

ok "$lh" issue close 1
contains .localhub/issues/closed/001-add-login-page.md "status: closed"
ok "$lh" issue list
has "#002  open    Second"
lacks "waits for"
git stash -q
ok "$lh" issue start 3 --from main
has "from main"
[ ! -e login.txt ] || fail "issue 3 should start from main, not issue 1"
git switch -q main
ok "$lh" issue start 3
has "Switched to feature/issue-003-third"
ng "$lh" issue start 1
has "not open"
git switch -q feature/issue-001-add-login-page
ok "$lh" issue block 3 "stuck"
ok "$lh" issue close 3
contains .localhub/issues/closed/003-third.md "status: closed"

# flush lists each edited file once.
echo "$PWD/login.txt" >.localhub/tmp/edited-files.txt
echo "$PWD/login.txt" >>.localhub/tmp/edited-files.txt
ok "$lh" flush
contains .localhub/issues/closed/001-add-login-page.md "Edited 1 file:"
contains .localhub/issues/closed/001-add-login-page.md "- login.txt"
# issue show sums up the recorded files and lists the issue's reviews.
ok "$lh" issue show 1
has "Files edited by Claude Code: 1"
lacks "### auto"
has "Reviews:"
has "#001  done   approve"
ok "$lh" issue show 1 --full
has "### auto"
lacks "Reviews:"
start_serve
get /issues/1
has 'href="/reviews/1"'
has "Files edited by Claude Code"
get /reviews/1
has 'href="/issues/1"'
stop_serve
git stash -q

# ── memory ────────────────────────────────────────────────────────────
ok "$lh" memory add 'use "quotes" and \ backslash' --context zig
has "Added pattern p001"
ok "$lh" memory search QUOTES
has 'use \"quotes\" and \\ backslash'
ok "$lh" memory forget p001
ng "$lh" memory forget p001
ok "$lh" memory search quotes
has "No matching patterns."

# ── config ────────────────────────────────────────────────────────────
ok "$lh" config get base_branch
has "main"
ng "$lh" config set base_branch nope
has "does not exist"
git branch develop main
ok "$lh" config set base_branch develop
ok "$lh" config get
has "base_branch = develop"
ng "$lh" config set version 9
ng "$lh" config set next_issue_id 0
ng "$lh" config set nokey 1
ok "$lh" config set base_branch main

# ── git worktrees ─────────────────────────────────────────────────────
# An agent working in a worktree inside the repository shares .localhub/,
# but its branches and diffs are the worktree's, not the main checkout's.
here_branch=$(git branch --show-current)
git worktree add -q --detach wt/agent main
cd wt/agent || exit 1
ok "$lh" issue create "From a worktree"
has "Created issue #004"
ok "$lh" issue start 4
[ "$(git branch --show-current)" = "feature/issue-004-from-a-worktree" ] || fail "the worktree is not on the issue branch"
echo wt >wt.txt
ok "$lh" review start --issue 4
has "  wt.txt"
ok "$lh" issue close 4
cd ../.. || exit 1
[ "$(git branch --show-current)" = "$here_branch" ] || fail "lh switched the main checkout's branch"
exists .localhub/issues/closed/004-from-a-worktree.md
absent wt/agent/.localhub
git worktree remove --force wt/agent

# ── edit, depends, delete ─────────────────────────────────────────────
ok "$lh" issue create "メール送信" --slug email-send
has "Created issue #005"
exists .localhub/issues/open/005-email-send.md
ok "$lh" issue edit 5 --title "Send email" --body "Use SMTP"
contains .localhub/issues/open/005-email-send.md "title: Send email"
contains .localhub/issues/open/005-email-send.md "# Send email"
contains .localhub/issues/open/005-email-send.md "Use SMTP"
ok "$lh" issue edit 5 --slug send-email
exists .localhub/issues/open/005-send-email.md
ng "$lh" issue edit 5 --slug "Bad Slug"
ok "$lh" issue create "Needs email"
has "Created issue #006"
ok "$lh" issue depends 6 5
has "depends on 005"
ng "$lh" issue depends 5 6
has "already depends on"
ng "$lh" issue depends 6 6
ng "$lh" issue delete 5
has "#006 depend on #005"
ok "$lh" issue depends 6 ""
ok "$lh" issue delete 5
absent .localhub/issues/open/005-send-email.md
ok "$lh" issue delete 6

# ── import with depends:/slug: lines, and --dry-run ───────────────────
mkdir -p "$work/imp"
printf '# 一つ目\nslug: first-one\n\nBody 1\n' >"$work/imp/a.md"
printf '# Second import\ndepends: 7\n\nBody 2\n' >"$work/imp/b.md"
printf '# Too early\ndepends: 99\n' >"$work/imp/c.md"
ok "$lh" issue import --dry-run "$work/imp/a.md" "$work/imp/b.md"
has "#007  一つ目"
has "branch: feature/issue-007-first-one"
has "depends on: 007"
absent .localhub/issues/open/007-first-one.md
ng "$lh" issue import "$work/imp/a.md" "$work/imp/c.md"
has "#099 not found"
absent .localhub/issues/open/007-first-one.md
ok "$lh" issue import "$work/imp/a.md" "$work/imp/b.md"
contains .localhub/issues/open/008-second-import.md "depends: 007"

# ── link a branch made before lh, and start it in a worktree ─────────
git branch feature/changelog main
ok "$lh" issue link 7 feature/changelog
contains .localhub/issues/open/007-first-one.md "branch: feature/changelog"
ng "$lh" issue link 8 feature/changelog
has "already the branch"
echo dirty >>a.txt
ok "$lh" issue start 7 --worktree
has "/.lh-worktrees/changelog"
git checkout -q -- a.txt
[ "$(git branch --show-current)" = "$here_branch" ] || fail "--worktree switched the main checkout"
grep -qxF "/.lh-worktrees/" .git/info/exclude || fail ".lh-worktrees is not excluded"
cd .lh-worktrees/changelog || exit 1
[ "$(git branch --show-current)" = "feature/changelog" ] || fail "the worktree is not on the linked branch"
ok "$lh" issue start 7 --worktree
has "is checked out in"

# The Stop hook finds the issue of a linked branch.
echo "$PWD/x.txt" >../../.localhub/tmp/edited-files.txt
ok "$lh" flush
contains ../../.localhub/issues/open/007-first-one.md "- .lh-worktrees/changelog/x.txt"

# ── review --include-untracked, cancel ────────────────────────────────
echo brand-new >untracked.txt
echo brand-new >日本語.txt
ok "$lh" review start --issue 7 --include-untracked
has "Started review #003"
has "Included untracked files:"
ok "$lh" review diff 3
has "+brand-new"
has "+++ b/日本語.txt"
ok "$lh" review cancel 3
exists ../../.localhub/reviews/done/003/summary.md
contains ../../.localhub/reviews/done/003/summary.md "verdict: cancelled"
ng "$lh" review cancel 3

# A session that started a review is told once, at its next tool call, that it was cancelled.
hook() {
    printf '%s' "$2" | "$lh" review-watch "$1" >"$out" 2>&1 || fail "review-watch $1 failed"
    passed=$((passed + 1))
}
started='{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"lh review start"},"tool_response":{"stdout":"Started review #004\n"}}'
ok "$lh" review start
has "Started review #004 for issue #007 (the current branch's issue)"
hook record "$started"
hook check '{"session_id":"s1","tool_name":"Read","tool_input":{}}'
[ ! -s "$out" ] || fail "told before the review was cancelled"
ok "$lh" review cancel 4
hook check '{"session_id":"s2","tool_name":"Read","tool_input":{}}'
[ ! -s "$out" ] || fail "another session was told"
hook check '{"session_id":"s1","tool_name":"Read","tool_input":{}}'
has '"permissionDecision":"deny"'
has "Review #004 was cancelled"
hook check '{"session_id":"s1","tool_name":"Read","tool_input":{}}'
[ ! -s "$out" ] || fail "told twice"
# A session that cancels its own review is not told.
ng "$lh" review start --issue 7 --no-issue
ok "$lh" review start --no-issue
has "Started review #005"
lacks "for issue"
hook record '{"session_id":"s3","tool_response":{"stdout":"Started review #005\n"}}'
ok "$lh" review cancel 5
hook record '{"session_id":"s3","tool_response":{"stdout":"Cancelled review #005\n"}}'
hook check '{"session_id":"s3","tool_name":"Read","tool_input":{}}'
[ ! -s "$out" ] || fail "told about its own cancel"
hook check 'not json'
hook check '{"session_id":"../x","tool_name":"Read"}'

# ── timeline, comments, review link, references ───────────────────────
ok "$lh" review link 5 7
has "Review #005 now belongs to issue #007"
ok "$lh" review unlink 4
has "Review #004 no longer belongs to issue #007"
ng "$lh" review link 5 99
ok "$lh" issue comment 7 "to be deleted"
ok "$lh" issue comment 7 "see review#3, issue#8@a.txt and @a.txt:1"
ok "$lh" issue show 7
has "Activity:"
has "linked the branch feature/changelog"
has "review#3 started"
has "review#3: cancelled"
has "review#4 unlinked from this issue"
has "review#5 linked to this issue"
has "comment 2:"
ok "$lh" issue uncomment 7 1
has "Deleted comment 1"
ng "$lh" issue uncomment 7 2
ok "$lh" issue show 7
lacks "to be deleted"
has "comment 1:"
contains ../../.localhub/reviews/done/005/info "issue: 007"
cd ../.. || exit 1
start_serve
get /issues/7
has "<h2>Activity</h2>"
has '<a class="ref" href="/reviews/3">review#3</a>'
# issue#8 has no branch: its file reference uses the base branch.
has 'href="/blob/main/a.txt">issue#8@a.txt</a>'
has 'href="/blob/feature/changelog/a.txt#L1">@a.txt:1</a>'
get /blob/feature/changelog/a.txt
has "HTTP/1.1 200"
has '<tr id="L1">'
has '"@feature/changelog:a.txt"'
get /blob/feature/nope/a.txt
has "HTTP/1.1 404"
get /blob/feature/changelog/../a.txt
has "HTTP/1.1 404"
get /blob/a.txt
has "HTTP/1.1 404"
# Branch names link to the branch's files.
get /issues/7
has '<a class="branch" href="/commits/feature/changelog"><code>feature/changelog</code></a>'
# A branch's page lists its commits; each has a page with its diff.
get /commits/feature/changelog
has "HTTP/1.1 200"
has '<a class="tab" href="/tree/feature/changelog">Files</a>'
commit=$(git rev-parse feature/changelog)
has "<a href=\"/commit/$commit\">"
get "/commit/$commit"
has "HTTP/1.1 200"
has "<h2>Changed files"
get /commits/feature/nope
has "HTTP/1.1 404"
get /commit/ffffffff
has "HTTP/1.1 404"
get /commit/--all
has "HTTP/1.1 404"
get /tree/feature/changelog
has "HTTP/1.1 200"
has '<a class="tab on" href="/tree/feature/changelog">Files</a>'
has 'href="/blob/feature/changelog/a.txt">a.txt</a>'
get /tree/feature/changelog/
has "HTTP/1.1 200"
get /tree/feature/nope
has "HTTP/1.1 404"
get /tree/feature/changelog/../x
has "HTTP/1.1 404"
stop_serve
git worktree remove --force .lh-worktrees/changelog
ok "$lh" issue close 7
ok "$lh" issue close 8
p1=$PWD

# ── review merge ──────────────────────────────────────────────────────
new_repo pm
ok "$lh" init
ok "$lh" issue create "Merge me"
ok "$lh" issue create "Also fixed"
ok "$lh" issue create "Squash me"
ok "$lh" issue create "Conflicting"
ok "$lh" issue start 1
echo b >b.txt && git add b.txt && git commit -qm "Add b"
ok "$lh" review start
ok "$lh" review link 1 2
has "Review #001 now belongs to issue #002"
ok "$lh" review link 1 2
has "already belongs"
contains .localhub/reviews/active/001/info "issue: 001 002"
ok "$lh" review unlink 1 2
has "no longer belongs to issue #002"
ng "$lh" review merge 1
has "not approved"
ok "$lh" review verdict 1 approve
# Only what was reviewed is merged.
echo c >c.txt && git add c.txt && git commit -qm "Add c"
ng "$lh" review merge 1
has "has changed since review #001"
ok "$lh" review start
ok "$lh" review link 2 2
ok "$lh" review verdict 2 approve
# main is checked out nowhere: only the branch moves.
ok "$lh" review merge 2
has "Merged review #002: feature/issue-001-merge-me into main"
has "Moved issue #001 to .localhub/issues/closed/"
has "Moved issue #002 to .localhub/issues/closed/"
[ "$(git rev-list --parents -n 1 main | wc -w)" -eq 3 ] || fail "review merge made no merge commit"
git log -1 --format=%s main >"$out"
has "Merge review#2: feature/issue-001-merge-me (issue#1, issue#2)"
git show main:c.txt >/dev/null 2>&1 || fail "c.txt is not on main"
ng "$lh" review merge 2
has "already merged"
ok "$lh" issue show 2
has "merged review#2: feature/issue-001-merge-me into main"
ok "$lh" review show 2
has "Merged: "
git switch -q main

# Squash from a worktree; main is checked out here, so its files move too.
ok "$lh" issue start 3 --worktree
cd .lh-worktrees/issue-003-squash-me || exit 1
echo d >d.txt && git add d.txt && git commit -qm "Add d"
echo e >e.txt && git add e.txt && git commit -qm "Add e"
ok "$lh" review start
ok "$lh" review verdict 3 approve
cd ../.. || exit 1
echo dirty >>a.txt
ng "$lh" review merge 3 --squash --delete-branch
has "main has uncommitted changes"
git checkout -q -- a.txt
ok "$lh" review merge 3 --squash --delete-branch
has "Removed the worktree"
has "Deleted the branch feature/issue-003-squash-me"
exists e.txt
[ "$(git rev-list --parents -n 1 HEAD | wc -w)" -eq 2 ] || fail "--squash made a merge commit"
absent .lh-worktrees/issue-003-squash-me
clean

# A conflict merges nothing and closes nothing.
ok "$lh" issue start 4
echo theirs >a.txt && git commit -qam "Change a"
ok "$lh" review start
ok "$lh" review verdict 4 approve
git switch -q main
echo ours >a.txt && git commit -qam "Change a on main"
before=$(git rev-parse main)
ng "$lh" review merge 4
has "does not merge cleanly"
[ "$(git rev-parse main)" = "$before" ] || fail "a conflicting merge moved main"
exists .localhub/issues/open/004-conflicting.md

# Merge from the review page.
ok "$lh" issue create "From the browser"
ok "$lh" issue start 5
echo f >f.txt && git add f.txt && git commit -qm "Add f"
ok "$lh" review start
git switch -q main
start_serve
get /reviews/5
has '<h2>Commits <span class="muted">1</span></h2>'
has "Add f</td>"
has '<form class="verdict" method="post" action="/reviews/5/verdict">'
lacks '/reviews/5/merge'
csrf=$(sed -n 's/.*name="csrf" value="\([0-9a-f]*\)".*/\1/p' "$out" | head -n 1)
[ -n "$csrf" ] || fail "no csrf value on the review page"
# Post a form: post <path> <form> [<origin>].
post() {
    read -r port token _ <.localhub/tmp/serve
    exec 3<>"/dev/tcp/127.0.0.1/$port" || fail "cannot connect to lh serve"
    printf 'POST %s HTTP/1.1\r\nHost: 127.0.0.1:%s\r\nCookie: lh_%s=%s\r\nOrigin: %s\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' \
        "$1" "$port" "$port" "$token" "${3-http://127.0.0.1:$port}" "${#2}" "$2" >&3
    cat <&3 >"$out"
    exec 3<&-
    passed=$((passed + 1))
}
# Comments, verdict and merge from the pages.
has '<form class="composer" method="post" action="/reviews/5/finding">'
has '<button type="button" class="addc" data-at="f.txt:1"'
post /reviews/5/finding "csrf=$csrf&at=f.txt%3A1&perspective=human&text=Why+%2A%2Af%2A%2A%3F"
has "HTTP/1.1 303"
has "location: /reviews/5"
contains .localhub/reviews/active/005/human.md "Why **f**?"
contains .localhub/reviews/active/005/human.md "f.txt"
post /reviews/5/finding "csrf=$csrf&at=&perspective=no+spaces&text=x"
has "HTTP/1.1 409"
has "perspective must use only"
# A later review of the issue lists the earlier review's open findings,
# and resolves them.
ok "$lh" review show 5
has "[human.1]"
git switch -q feature/issue-005-from-the-browser
ok "$lh" review start
has "Unresolved findings of earlier reviews (1)"
has "review#005 human.1  f.txt:1  Why **f**?"
git switch -q main
ok "$lh" review verdict 6 approve
has "approving with 1 unresolved finding"
get /reviews/6
has "Unresolved from earlier reviews"
has 'action="/reviews/5/resolve"'
has '<div id="c5-human.1" class="finding'
has '<nav class="walk"'
post /reviews/5/resolve "csrf=$csrf&finding=human.1&in=006&do=resolve"
has "HTTP/1.1 303"
has "location: /reviews/006#c5-human.1"
contains .localhub/reviews/active/005/resolved "human.1"
get /reviews/6
lacks "Unresolved from earlier reviews"
get /reviews/5
has '<span class="label s-approve">resolved</span>'
post /reviews/5/resolve "csrf=$csrf&finding=human.1&in=006&do=unresolve"
has "HTTP/1.1 303"
get /reviews/6
has "Unresolved from earlier reviews"
ng "$lh" review resolve 5 human.9
has "has no finding human.9"
ok "$lh" review resolve 5 human.1 --in 6 --note "Fixed in f.txt"
ok "$lh" review show 5
has "(resolved in review#006)"
has "  Fixed in f.txt"
# Replies to findings.
ng "$lh" review reply 5 human.9 "x"
ng "$lh" review reply 5 human.1 " "
has "the reply is empty"
ok "$lh" review reply 5 human.1 "$(printf 'Kept on purpose\n### not a heading')"
ok "$lh" review show 5
has "   |   "
has "Kept on purpose"
has " ### not a heading"
post /reviews/5/reply "csrf=$csrf&finding=human.1&in=006&text=From+the+page"
has "HTTP/1.1 303"
has "location: /reviews/006"
get /reviews/6
lacks "Unresolved from earlier reviews"
get /reviews/5
has '<ul class="replies">'
has "From the page"
has 'action="/reviews/5/reply"'
post /reviews/5/verdict "csrf=$csrf&verdict=maybe"
has "HTTP/1.1 404"
post /reviews/5/verdict "csrf=$csrf&verdict=approve"
has "HTTP/1.1 303"
has "location: /reviews/5"
get /reviews/5
has '<form method="post" action="/reviews/5/merge">'
get /issues/5
has '<form class="composer" method="post" action="/issues/5/comment">'
has 'e.target.form.requestSubmit()'
post /issues/5/comment "csrf=$csrf&text=From+the+page%0D%0Asecond+line+%26+more"
has "HTTP/1.1 303"
has "location: /issues/5"
contains .localhub/issues/open/005-from-the-browser.md "From the page"
contains .localhub/issues/open/005-from-the-browser.md "second line & more"
post /issues/5/comment "csrf=$csrf&text=+"
has "HTTP/1.1 409"
has "the comment is empty"
post /reviews/5/merge "csrf=$csrf" "http://evil.example"
has "HTTP/1.1 403"
post /reviews/5/merge "csrf=wrong"
has "HTTP/1.1 403"
post /reviews/4/merge "csrf=$csrf"
has "HTTP/1.1 409"
has "does not merge cleanly"
post /reviews/5/merge "csrf=$csrf&delete_branch=on"
has "HTTP/1.1 303"
has "location: /reviews/5"
exists .localhub/issues/closed/005-from-the-browser.md
exists f.txt
git rev-parse --verify --quiet feature/issue-005-from-the-browser >/dev/null && fail "the branch was not deleted"
get /reviews/5
has '<span class="label s-merged">merged</span>'
lacks '<form method="post"'
lacks 'class="addc"'
stop_serve
cd "$p1" || exit 1

# ── check-deny ────────────────────────────────────────────────────────
ok deny_json '"git -C . reset --hard"'
has '"permissionDecision":"deny"'
ok deny_json '"git commit -m \"rm -rf is denied\""'
lacks "deny"
printf 'not json' | "$lh" check-deny >"$out" 2>&1
has '"permissionDecision":"deny"'

# ── log-permission ────────────────────────────────────────────────────
printf '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}' | sh .localhub/hooks/log-permission.sh
contains .localhub/hooks/permission.log "Bash(git:*) | git push origin main"
printf 'not json' | "$lh" log-permission >"$out" 2>&1 || fail "log-permission must not fail on bad input"


# ── status ────────────────────────────────────────────────────────────
ok "$lh" status
has "Base branch: main"
has "Issues: 1 open, 0 blocked, 5 closed"
has "#002  open    Second"

# ── uninstall ─────────────────────────────────────────────────────────
git switch -q main
ok "$lh" uninstall --dry-run
has "keep       .claude/commands/lh-work.md"
exists .claude/commands/lh-review.md
ok "$lh" uninstall
absent .claude/commands/lh-review.md
absent .claude/commands/lh-work.md.lh-new
absent .claude/settings.local.json
absent CLAUDE.local.md
exists .claude/commands/lh-work.md
exists .localhub/issues
clean
ok "$lh" uninstall --purge
absent .localhub
clean

# Settings and notes the user had before lh are kept.
new_repo p2
mkdir -p .claude
printf '{"model":"x"}\n' >.claude/settings.local.json
printf '# Mine\n' >CLAUDE.local.md
ok "$lh" init
ok "$lh" uninstall --purge
contains .claude/settings.local.json '"model": "x"'
if grep -qF 'lh' .claude/settings.local.json; then fail "lh settings left in settings.local.json"; fi
[ "$(cat CLAUDE.local.md)" = "# Mine" ] || fail "CLAUDE.local.md changed: $(cat CLAUDE.local.md)"

# ── safe-rm ───────────────────────────────────────────────────────────
# Every refusal must leave all files unchanged, and every deletion must remove
# exactly the expected path. Only paths inside $work are passed to safe-rm;
# cases involving /tmp or system files are in scripts/e2e-isolated.sh, which
# runs them in a throwaway container.
sr="$work/sr"
mkdir -p "$sr/proj/build/x" "$sr/proj/gen/out" "$sr/proj/nested/deep" "$sr/proj/keep" \
    "$sr/proj/.git/objects" "$sr/proj/.localhub/issues" "$sr/proj/sub/.git" "$sr/outside/data"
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
    ng "$lh" safe-rm "$@"
    after=$(snapshot)
    [ "$before" = "$after" ] || fail "safe-rm $* changed files"
    if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: no file changed)"; fi
}

# deleted <path> <absolute path expected to go>: exactly that path is removed.
deleted() {
    local before after expected
    before=$(snapshot)
    ok "$lh" safe-rm "$1"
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
refused .localhub/issues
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
ng "$lh" safe-rm build2 ../outside
absent build2
exists "$outside/data/keep.txt"

echo "e2e: $passed checks passed"
