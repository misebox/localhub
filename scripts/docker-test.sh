#!/usr/bin/env bash
# Run the e2e tests in a throwaway Docker container, including the lh safe-rm
# tests that pass /tmp and system paths (scripts/e2e-isolated.sh).
# Usage: scripts/docker-test.sh [all|e2e|isolated]   (default: all)
#
# The binary and scripts are copied into the image; the container mounts
# nothing from this machine, has no network, runs as a non-root user without
# extra privileges, and is removed afterwards, so a bug cannot touch your files.

set -euo pipefail

e2e='/opt/lh-test/scripts/e2e.sh /opt/lh-test/bin/lh'
isolated='/opt/lh-test/scripts/e2e-isolated.sh /opt/lh-test/bin/lh'
case "${1:-all}" in
    all) tests="$e2e && $isolated" ;;
    e2e) tests=$e2e ;;
    isolated) tests=$isolated ;;
    *) echo "usage: $0 [all|e2e|isolated]" >&2; exit 1 ;;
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

# Build context: only the Dockerfile, the binary and the two test scripts.
context=.zig-cache/docker/context
mkdir -p "$context"
cp scripts/docker/Dockerfile scripts/e2e.sh scripts/e2e-isolated.sh "$out/bin/lh" "$context/"

image=lh-test
docker build -q -t "$image" "$context" >/dev/null

docker run --rm \
    --network none \
    --read-only --tmpfs /tmp --tmpfs /home/tester:exec,uid=1000,gid=1000 \
    -e E2E_DIR=/home/tester/e2e \
    "$image" \
    bash -c "$tests"
