#!/usr/bin/env bash
# Run the e2e tests in a throwaway Docker container, including the lh safe-rm
# tests that ask lh to delete /tmp, / and /etc (scripts/e2e-isolated.sh).
#
# Usage: scripts/docker-test.sh [all|e2e|isolated] [--once] [-v|--verbose]
#        scripts/docker-test.sh clean
#   all           e2e.sh and e2e-isolated.sh (default)
#   --once        also delete the base image afterwards
#   -v, --verbose print each step, and every check with its command and output
#   clean         delete everything this script made in Docker
#
# The base image (lh-test-base: debian slim with git) is built once and
# reused. Each run starts one container with no mounts, no network, a
# non-root user, no extra privileges and a read-only root, sends lh and e2e.sh
# into it through stdin, runs the tests with ctr (scripts/docker/container.sh)
# and removes the container at the end, whatever happened.

set -euo pipefail

image=lh-test-base

clean() {
    # lh-test is the image older versions of this script built.
    for name in "$image" lh-test; do
        if docker image inspect "$name" >/dev/null 2>&1; then
            docker image rm "$name" >/dev/null
            echo "Removed image $name"
        fi
    done
}

tests=all
once=false
verbose=0
for arg in "$@"; do
    case "$arg" in
        all | e2e | isolated) tests=$arg ;;
        --once) once=true ;;
        -v | --verbose) verbose=1 ;;
        clean) clean; exit 0 ;;
        *) echo "usage: $0 [all|e2e|isolated] [--once] [-v|--verbose] | clean" >&2; exit 1 ;;
    esac
done

# step <message>: shown with --verbose only.
step() { if [ "$verbose" = 1 ]; then echo "==> $*"; fi; }

cd "$(dirname "$0")/.."

case "$(uname -m)" in
    arm64 | aarch64) target=aarch64-linux ;;
    x86_64 | amd64) target=x86_64-linux ;;
    *) echo "error: unsupported machine: $(uname -m)" >&2; exit 1 ;;
esac

want=$(sed -n 's/^    \.minimum_zig_version = "\(.*\)",$/\1/p' build.zig.zon)
if command -v zig >/dev/null 2>&1 && [ "$(zig version)" = "$want" ]; then
    zig=(zig)
else
    zig=(mise exec "zig@$want" -- zig)
fi

out=.zig-cache/docker/$target
echo "Building lh for $target"
"${zig[@]}" build -Dtarget="$target" -Doptimize=ReleaseSafe --prefix "$out"
step "Built $out/bin/lh"

# Unchanged Dockerfile: Docker reuses the cached image, nothing piles up.
if docker image inspect "$image" >/dev/null 2>&1; then
    step "Image $image exists; rebuilding only if scripts/docker/Dockerfile changed"
else
    step "Building image $image from scripts/docker/Dockerfile (first run downloads debian:trixie-slim)"
fi
docker build -q -t "$image" scripts/docker >/dev/null

step "Starting a container from $image: no mounts, no network, user tester, read-only root, tmpfs /tmp and /home/tester"
cid=$(docker run -d --rm \
    --network none \
    --read-only --tmpfs /tmp --tmpfs /home/tester:exec,uid=1000,gid=1000 \
    "$image" sleep infinity)
finish() {
    docker rm -f "$cid" >/dev/null 2>&1 || true
    step "Removed the container"
    if $once; then
        step "Deleting image $image (--once)"
        clean
    fi
}
trap finish EXIT
# ctr stops this script with SIGTERM; exit so that finish runs.
trap 'exit 1' TERM INT

dir=/home/tester/lh-test
cwd=/home/tester
source scripts/docker/container.sh

step "Sending into it: scripts/e2e.sh, $out/bin/lh -> $dir/"
ctr mkdir -p "$dir"
# Stream the files straight from where they are; no macOS metadata.
COPYFILE_DISABLE=1 tar --no-xattrs -cf - -C scripts e2e.sh -C "$PWD/$out/bin" lh |
    ctr_stdin tar -xf - -C "$dir"

status=0
if [ "$tests" != isolated ]; then
    step "Running in the container: $dir/e2e.sh $dir/lh"
    ctr env E2E_DIR=/home/tester/e2e E2E_VERBOSE="$verbose" "$dir/e2e.sh" "$dir/lh" || status=$?
fi
if [ "$status" = 0 ] && [ "$tests" != e2e ]; then
    step "Running scripts/e2e-isolated.sh against the container"
    E2E_VERBOSE=$verbose scripts/e2e-isolated.sh --container "$cid" "$dir/lh" || status=$?
fi
step "Tests finished with status $status"
exit "$status"
