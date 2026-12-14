#!/usr/bin/env bash
# lh safe-rm tests that pass /tmp and system paths to safe-rm. A bug here
# could delete real files, so the tests themselves only run inside the
# throwaway container of scripts/docker-test.sh.
# Usage: scripts/e2e-isolated.sh [-v|--verbose] [--once]
#   On your machine, this builds lh for Linux and reruns itself in that
#   container (options go to scripts/docker-test.sh). Inside the container,
#   it is given the lh to test.

set -uo pipefail

if [ "${LH_TEST_CONTAINER:-}" != "1" ] || [ ! -f /.dockerenv ]; then
    echo "Not in the test container: running these tests in Docker (scripts/docker-test.sh isolated)"
    exec "$(dirname "$0")/docker-test.sh" isolated "$@"
fi

lh=$1
[ -x "$lh" ] || { echo "usage: $0 <path-to-lh>" >&2; exit 1; }

out=$(mktemp)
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
ok() { "$@" >"$out" 2>&1 || fail "expected success: $*"; passed=$((passed + 1)); show "succeeds" "$@"; }
ng() { if "$@" >"$out" 2>&1; then fail "expected failure: $*"; fi; passed=$((passed + 1)); show "fails as expected" "$@"; }
has() { grep -qF -- "$1" "$out" || fail "output lacks: $1"; }

T=$(mktemp -d /tmp/lh-iso.XXXXXX)
T=$(cd "$T" && pwd -P)
mkdir -p "$T/tproj/src" "$T/tproj/.git" "$T/junk"
echo keep >"$T/keep.txt"
ln -s /etc "$T/etc-link"

# Everything this test could reach: its own tree, /tmp's top level and /etc.
snapshot() {
    (cd "$T" && find . | LC_ALL=C sort)
    ls -A /tmp | LC_ALL=C sort
    (cd /etc && find . 2>/dev/null | LC_ALL=C sort)
}

# refused <reason> <path>...: refused with that reason, and nothing changes.
refused() {
    local reason=$1 before after
    shift
    before=$(snapshot)
    ng "$lh" safe-rm "$@"
    has "refused"
    has "$reason"
    after=$(snapshot)
    [ "$before" = "$after" ] || fail "safe-rm $* changed files"
    if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: no file changed)"; fi
}

here="it is the current directory or contains it"
git_reason=".git and .localhub are never deleted"
outside="outside the current directory and /tmp"

# ── A project under /tmp ──────────────────────────────────────────────
cd "$T/tproj" || exit 1
refused "$here" .
refused "$here" ../tproj
refused "$here" ..
refused "$git_reason" .git
refused "$git_reason" ../tproj/.git
cd src || exit 1
refused "$here" ../../tproj
refused "$here" ..
cd "$T/tproj" || exit 1

# ── /tmp itself and above ─────────────────────────────────────────────
# From inside /tmp, /tmp and / contain the current directory.
refused "$here" /tmp
refused "$here" /tmp/
refused "$here" /tmp/.
refused "$here" /tmp/..
refused "$here" ../..
ng "$lh" safe-rm /
has "InvalidPath"
# From outside /tmp, /tmp itself is still not "inside /tmp".
cd "$HOME" || exit 1
refused "$outside" /tmp
refused "$outside" /tmp/.
cd "$T/tproj" || exit 1
[ -d /tmp ] && [ -d "$T" ] || fail "/tmp or the test directory is gone"

# ── System files ──────────────────────────────────────────────────────
refused "$outside" /etc/hosts
refused "$outside" /etc
refused "$outside" "$T/etc-link/hosts"
refused "$outside" /tmp/../etc/hosts
[ -f /etc/hosts ] || fail "/etc/hosts is gone"

# ── Allowed under /tmp: exactly the target goes ──────────────────────
before=$(cd "$T" && find . | LC_ALL=C sort)
ok "$lh" safe-rm ../junk
has "deleted: $T/junk"
after=$(cd "$T" && find . | LC_ALL=C sort)
[ "$(printf '%s\n' "$before" | grep -v '^\./junk$')" = "$after" ] || fail "safe-rm ../junk changed more than junk"
if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: only $T/junk was removed)"; fi

# A symlink to /etc is removed itself; /etc stays.
ok "$lh" safe-rm "$T/etc-link"
has "deleted: $T/etc-link"
[ ! -L "$T/etc-link" ] || fail "the link is still there"
[ -f /etc/hosts ] || fail "/etc/hosts is gone"

echo "e2e-isolated: $passed checks passed"
