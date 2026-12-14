#!/usr/bin/env bash
# lh safe-rm tests that ask lh to delete /tmp, / and /etc.
#
# Every command of these tests runs in a throwaway Docker container through
# ctr (docker exec, scripts/docker/container.sh), which checks inside the
# container before each command and stops everything if it is not the test
# container. On this machine the script only runs docker and compares the
# text the container prints; it reads and writes no files here.
#
# Usage: scripts/e2e-isolated.sh [-v|--verbose] [--once]
#   builds lh and starts the container through scripts/docker-test.sh, which
#   then calls: scripts/e2e-isolated.sh --container <id> <lh in the container>

set -uo pipefail

if [ "${1:-}" != "--container" ]; then
    exec "$(dirname "$0")/docker-test.sh" isolated "$@"
fi
[ $# -eq 3 ] || { echo "usage: $0 --container <id> <lh in the container>" >&2; exit 1; }
cid=$2
lh=$3

# ctr <command>...: run a command in the container, in its directory $cwd,
# after a check in the container that stops everything if it is not the test
# container.
cwd=/home/tester
source "$(dirname "$0")/docker/container.sh"

# Refuse unless the container is set up the way docker-test.sh starts it.
expect() {
    local got
    got=$(docker inspect -f "$1" "$cid") || exit 1
    [ "$got" = "$2" ] || { echo "refusing to run: container $1 is '$got', not '$2'" >&2; exit 1; }
}
expect '{{len .Mounts}}' 0
expect '{{.HostConfig.Privileged}}' false
expect '{{.HostConfig.ReadonlyRootfs}}' true
expect '{{.HostConfig.NetworkMode}}' none
expect '{{.Config.User}}' tester

output=""
passed=0
fail() {
    echo "FAIL: $*" >&2
    [ -n "$output" ] && printf '%s\n' "$output" | sed 's/^/  | /' >&2
    exit 1
}
# E2E_VERBOSE=1: print every check with its command and output.
show() {
    [ "${E2E_VERBOSE:-}" = "1" ] || return 0
    echo "PASS [$1] in container $cwd: ${*:2}"
    printf '%s\n' "$output" | sed 's/^/     | /'
}
verbose_note() { if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: $*)"; fi; }
# ok/ng <command>...: the command must succeed/fail; its output is kept.
ok() { output=$("$@" 2>&1) || fail "expected success: $*"; passed=$((passed + 1)); show "succeeds" "$@"; }
ng() { if output=$("$@" 2>&1); then fail "expected failure: $*"; fi; passed=$((passed + 1)); show "fails as expected" "$@"; }
has() { grep -qF -- "$1" <<<"$output" || fail "output lacks: $1"; }

# Test tree in the container's /tmp.
T=$(ctr mktemp -d /tmp/lh-iso.XXXXXX) || fail "mktemp in the container"
case "$T" in
    /tmp/lh-iso.?*) ;;
    *) fail "unexpected test directory: '$T'" ;;
esac
ctr mkdir -p "$T/tproj/src" "$T/tproj/.git" "$T/junk" || fail "mkdir in the container"
ctr touch "$T/keep.txt" || fail "touch in the container"
ctr ln -s /etc "$T/etc-link" || fail "ln in the container"

# Everything in the container the tests could reach: the test tree, /tmp's
# top level and /etc.
snapshot() { ctr sh -c "cd '$T' && find . | sort; ls -A /tmp | sort; cd /etc && find . 2>/dev/null | sort"; }

# refused <reason> <path>...: lh refuses with that reason, and nothing changes.
refused() {
    local reason=$1 before
    shift
    before=$(snapshot)
    ng ctr "$lh" safe-rm "$@"
    has "refused"
    has "$reason"
    [ "$before" = "$(snapshot)" ] || fail "safe-rm $* changed files in the container"
    verbose_note "no file changed"
}

here="it is the current directory or contains it"
git_reason=".git and .localhub are never deleted"
outside="outside the current directory and /tmp"

# ── A project under /tmp ──────────────────────────────────────────────
cwd=$T/tproj
refused "$here" .
refused "$here" ../tproj
refused "$here" ..
refused "$git_reason" .git
refused "$git_reason" ../tproj/.git
cwd=$T/tproj/src
refused "$here" ../../tproj
refused "$here" ..
cwd=$T/tproj

# ── /tmp itself and above ─────────────────────────────────────────────
# From inside /tmp, /tmp and / contain the current directory.
refused "$here" /tmp
refused "$here" /tmp/
refused "$here" /tmp/.
refused "$here" /tmp/..
refused "$here" ../..
before=$(snapshot)
ng ctr "$lh" safe-rm /
has "InvalidPath"
[ "$before" = "$(snapshot)" ] || fail "safe-rm / changed files in the container"
verbose_note "no file changed"
# From outside /tmp, /tmp itself is still not "inside /tmp".
cwd=/home/tester
refused "$outside" /tmp
refused "$outside" /tmp/.
cwd=$T/tproj
ctr test -d "$T" || fail "the test directory is gone"

# ── System files ──────────────────────────────────────────────────────
refused "$outside" /etc/hosts
refused "$outside" /etc
refused "$outside" "$T/etc-link/hosts"
refused "$outside" /tmp/../etc/hosts
ctr test -f /etc/hosts || fail "/etc/hosts is gone"

# ── Allowed under /tmp: exactly the target goes ──────────────────────
before=$(ctr sh -c "cd '$T' && find . | sort")
ok ctr "$lh" safe-rm ../junk
has "deleted: $T/junk"
[ "$(grep -v '^\./junk$' <<<"$before")" = "$(ctr sh -c "cd '$T' && find . | sort")" ] ||
    fail "safe-rm ../junk changed more than junk"
verbose_note "only $T/junk was removed"

# A symlink to /etc is removed itself; /etc stays.
ok ctr "$lh" safe-rm "$T/etc-link"
has "deleted: $T/etc-link"
ctr test ! -L "$T/etc-link" || fail "the link is still there"
ctr test -f /etc/hosts || fail "/etc/hosts is gone"

echo "e2e-isolated: $passed checks passed"
