# Sourced by scripts/docker-test.sh and scripts/e2e-isolated.sh.
#
# ctr <command>...       run a command in the test container ($cid), in $cwd
# ctr_stdin <command>... the same, with this script's stdin passed through
#
# Before every command, a check runs inside the container: /.dockerenv and
# /etc/lh-test-container exist (the marker only the lh-test-base image has),
# the user is not root and / is mounted read-only. If any of these fails, the
# command does not run and the whole script stops.

guard_failed=213
guard='
if [ -f /.dockerenv ] && [ -f /etc/lh-test-container ] && [ "$(id -u)" != 0 ] &&
    awk '\''$2 == "/" && $4 ~ /(^|,)ro(,|$)/ { ro = 1 } END { exit !ro }'\'' /proc/mounts
then
    exec "$@"
fi
echo "not in the lh test container: refusing to run: $*" >&2
exit '"$guard_failed"

cwd=${cwd:-/home/tester}
top_pid=$$

_ctr() {
    local status=0
    if [ -z "${cid:-}" ]; then
        echo "no test container" >&2
        kill -TERM "$top_pid"
        exit 1
    fi
    docker exec "$@" || status=$?
    if [ "$status" -eq "$guard_failed" ]; then
        echo "stopping: a command was about to run outside the test container" >&2
        kill -TERM "$top_pid"
        exit 1
    fi
    return "$status"
}
ctr() { _ctr -w "$cwd" -e LC_ALL=C "$cid" sh -c "$guard" ctr "$@"; }
ctr_stdin() { _ctr -i -w "$cwd" -e LC_ALL=C "$cid" sh -c "$guard" ctr "$@"; }
