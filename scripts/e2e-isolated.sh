#!/usr/bin/env bash
# lh hook safe-rm tests that ask lh to delete /tmp, / and /etc.
#
# Every command of these tests runs in a throwaway Docker container through
# ctr (docker exec, scripts/docker/container.sh), which checks inside the
# container before each command and stops everything if it is not the test
# container. On this machine the script only runs docker and compares the
# text the container prints in shell variables.
#
# Usage: scripts/e2e-isolated.sh [-v|--verbose] [--once]
#   builds lh and starts the container through scripts/docker-test.sh, which
#   then calls: scripts/e2e-isolated.sh --container <id> <lh in the container>

set -uo pipefail

if [ "${1:-}" != "--container" ]; then
    exec "$(dirname "$0")/docker-test.sh" "$@" isolated
fi
[ $# -eq 3 ] || { echo "usage: $0 --container <id> <lh in the container>" >&2; exit 1; }
cid=$2
lh=$3

# ctr <command>...: run a command in the container, in its directory $cwd,
# after a check in the container that stops everything if it is not the test
# container.
cwd=/home/tester
source "$(dirname "$0")/docker/container.sh"

output=""
passed=0
# fail <message>: stop the whole script, also when called inside $(...).
fail() {
    echo "FAIL: $*" >&2
    [ -n "$output" ] && printf '%s\n' "$output" | sed 's/^/  | /' >&2
    kill -TERM "$top_pid"
    exit 1
}

# Refuse unless the container is set up the way docker-test.sh starts it.
expect() {
    local got
    got=$(docker inspect -f "$1" "$cid") || fail "docker inspect $cid"
    [ "$got" = "$2" ] || fail "refusing to run: container $1 is '$got', not '$2'"
}
expect '{{len .Mounts}}' 0
expect '{{.HostConfig.Privileged}}' false
expect '{{.HostConfig.ReadonlyRootfs}}' true
expect '{{.HostConfig.NetworkMode}}' none
expect '{{.Config.User}}' tester

# E2E_VERBOSE=1: print every check with its command and output.
show() {
    [ "${E2E_VERBOSE:-}" = "1" ] || return 0
    echo "PASS [$1] in container $cwd: ${*:2}"
    printf '%s\n' "$output" | sed 's/^/     | /'
}
verbose_note() { if [ "${E2E_VERBOSE:-}" = "1" ]; then echo "     (checked: $*)"; fi; }
# ok <command>...: exits 0. ng <command>...: exits 1, as lh hook safe-rm does when
# it refuses or fails. The output is kept for has.
ok() {
    local s=0
    output=$("$@" 2>&1) || s=$?
    [ "$s" -eq 0 ] || fail "expected exit 0, got $s: $*"
    passed=$((passed + 1))
    show "exit 0" "$@"
}
ng() {
    local s=0
    output=$("$@" 2>&1) || s=$?
    [ "$s" -eq 1 ] || fail "expected exit 1, got $s: $*"
    passed=$((passed + 1))
    show "exit 1" "$@"
}
has() { case "$output" in *"$1"*) ;; *) fail "output lacks: $1" ;; esac; }

# Test tree in the container's /tmp, plus a writable target outside /tmp.
T=$(ctr mktemp -d /tmp/lh-iso.XXXXXX) || fail "mktemp in the container"
case "$T" in
    /tmp/lh-iso. | /tmp/lh-iso.*[!A-Za-z0-9]*) fail "unexpected test directory: '$T'" ;;
    /tmp/lh-iso.*) ;;
    *) fail "unexpected test directory: '$T'" ;;
esac
victim=/home/tester/victim
ctr mkdir -p "$T/tproj/src" "$T/tproj/.git" "$T/junk" "$T/junk2" "$T/junk3" \
    "$T/other/.git" "$T/other/.localhub/x" "$victim" || fail "mkdir in the container"
ctr touch "$T/keep.txt" "$victim/f" || fail "touch in the container"
ctr ln -s /etc "$T/etc-link" || fail "ln in the container"
ctr ln -s /tmp "$T/tproj/up" || fail "ln in the container"
ctr ln -s / "$T/root" || fail "ln in the container"
ctr ln -s "$victim" "$T/hlink" || fail "ln in the container"

# Everything in the container the tests could reach, one line per entry with
# its area: the test tree, /tmp's and /home/tester's top level, the victim
# tree and /etc. Errors become lines too, so they show up as differences.
snapshot() {
    local s
    s=$(ctr sh -c "set -e
        cd '$T'; find . 2>&1 | sed 's|^|T |'
        ls -A /tmp 2>&1 | sed 's|^|tmp |'
        ls -A /home/tester 2>&1 | sed 's|^|home |'
        cd '$victim'; find . 2>&1 | sed 's|^|victim |'
        cd /etc; find . 2>&1 | sed 's|^|etc |'" | LC_ALL=C sort) || fail "snapshot in the container"
    [ -n "$s" ] || fail "empty snapshot"
    printf '%s\n' "$s"
}

# refused <reason> <path>...: lh refuses with that reason, and nothing changes.
refused() {
    local reason=$1 before after
    shift
    before=$(snapshot)
    ng ctr "$lh" hook safe-rm "$@"
    has "refused"
    has "$reason"
    after=$(snapshot)
    [ "$before" = "$after" ] || fail "safe-rm $* changed files in the container"
    verbose_note "no file changed"
}

# removes <entry> <path>: lh deletes <path>, which is the snapshot line
# <entry> (a link or an empty directory), and nothing else changes.
removes() {
    local entry=$1 path=$2 before after
    before=$(snapshot)
    [ "$(printf '%s\n' "$before" | grep -cxF -- "$entry")" = 1 ] || fail "not in the snapshot: $entry"
    ok ctr "$lh" hook safe-rm "$path"
    has "deleted: "
    after=$(snapshot)
    [ "$(printf '%s\n' "$before" | grep -vxF -- "$entry")" = "$after" ] ||
        fail "safe-rm $path changed more or less than $entry"
    verbose_note "only $entry was removed"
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
refused "$here" /tmp//
refused "$here" //tmp
refused "$here" /tmp/.
refused "$here" /tmp/..
refused "$here" ../..
for p in / ///; do
    before=$(snapshot)
    ng ctr "$lh" hook safe-rm "$p"
    has "$p: InvalidPath"
    [ "$before" = "$(snapshot)" ] || fail "safe-rm $p changed files in the container"
    verbose_note "no file changed"
done
# From outside /tmp, /tmp itself is still not "inside /tmp".
cwd=/home/tester
refused "$outside" /tmp
refused "$outside" /tmp/.
cwd=$T/tproj

# ── Symlinks to /tmp and / ────────────────────────────────────────────
# Through a link, /tmp and / still contain the current directory.
refused "$here" up/.
refused "$here" "$T/root/tmp"
# A link as the last component is deleted itself, never its target.
removes "T ./tproj/up" up/
has "deleted: $T/tproj/up"
removes "T ./root" "$T/root"
has "deleted: $T/root"

# ── Outside the current directory and /tmp ───────────────────────────
# $victim is writable, so a wrong decision would really delete it.
refused "$outside" "$victim"
refused "$outside" "$T/../../home/tester/victim"
refused "$outside" "$T/hlink/f"
refused "$outside" /etc/hosts
refused "$outside" /etc
refused "$outside" "$T/etc-link/hosts"
refused "$outside" /tmp/../etc/hosts
has "resolved: /etc/hosts"

# ── .git and .localhub under /tmp, outside the current directory ──────
refused "$git_reason" "$T/other/.git"
refused "$git_reason" "$T/other/.localhub/x"

# ── Allowed under /tmp: exactly the target goes ──────────────────────
removes "T ./junk" ../junk
has "deleted: $T/junk"
cwd=/home/tester
removes "T ./junk3" "$T/junk3"
has "deleted: $T/junk3"
cwd=$T/tproj
removes "T ./etc-link" "$T/etc-link"
removes "T ./hlink" "$T/hlink"

# Several paths: each is judged on its own; the refusals do not stop the rest.
before=$(snapshot)
ng ctr "$lh" hook safe-rm / /tmp "$T/junk2"
has "/: InvalidPath"
has "refused: /tmp "
has "deleted: $T/junk2"
[ "$(printf '%s\n' "$before" | grep -vxF -- "T ./junk2")" = "$(snapshot)" ] ||
    fail "safe-rm / /tmp junk2 changed more or less than junk2"
verbose_note "only T ./junk2 was removed"

echo "e2e-isolated: $passed checks passed"
