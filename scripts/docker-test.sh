#!/usr/bin/env bash
# Run the e2e tests in a throwaway Docker container, including the lh safe-rm
# tests that pass /tmp and system paths (scripts/e2e-isolated.sh).
#
# Usage: scripts/docker-test.sh [all|e2e|isolated] [--once]
#        scripts/docker-test.sh clean
#   all       e2e.sh and e2e-isolated.sh (default)
#   --once    also delete the base image afterwards
#   clean     delete everything this script made in Docker
#
# The base image (lh-test-base: debian slim with git) is built once and
# reused. Each run streams the lh binary and the test scripts into a new
# container through stdin, so nothing is mounted from this machine. The
# container has no network, runs as a non-root user without extra privileges,
# has a read-only root, and is removed when it exits.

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
for arg in "$@"; do
    case "$arg" in
        all | e2e | isolated) tests=$arg ;;
        --once) once=true ;;
        clean) clean; exit 0 ;;
        *) echo "usage: $0 [all|e2e|isolated] [--once] | clean" >&2; exit 1 ;;
    esac
done

dir=/home/tester/lh-test
e2e="$dir/e2e.sh $dir/lh"
isolated="$dir/e2e-isolated.sh $dir/lh"
case "$tests" in
    all) run="$e2e && $isolated" ;;
    e2e) run=$e2e ;;
    isolated) run=$isolated ;;
esac

cd "$(dirname "$0")/.."

case "$(uname -m)" in
    arm64 | aarch64) target=aarch64-linux-musl ;;
    x86_64 | amd64) target=x86_64-linux-musl ;;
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

if $once; then trap clean EXIT; fi

# Unchanged Dockerfile: Docker reuses the cached image, nothing piles up.
docker build -q -t "$image" scripts/docker >/dev/null

# Stream the files straight from where they are; no macOS metadata.
COPYFILE_DISABLE=1 tar --no-xattrs -cf - -C scripts e2e.sh e2e-isolated.sh -C "$PWD/$out/bin" lh |
    docker run --rm -i \
        --network none \
        --read-only --tmpfs /tmp --tmpfs /home/tester:exec,uid=1000,gid=1000 \
        -e E2E_DIR=/home/tester/e2e \
        "$image" \
        bash -c "mkdir -p $dir && tar -xf - -C $dir && $run"
