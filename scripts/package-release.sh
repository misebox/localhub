#!/usr/bin/env bash
# Build lh for each release target and pack the release files:
# lh-<version>-<target>.tar.gz (lh and LICENSE) and SHA256SUMS.
# Usage: scripts/package-release.sh <version> <output directory>
#
# The release workflow runs it. It uploads nothing. The binary for this
# machine, if it is a target, must print `lh <version>`.

set -euo pipefail

fail() {
    echo "error: $*" >&2
    exit 1
}

[ $# -eq 2 ] || fail "usage: $0 <version> <output directory>"
version=$1
mkdir -p "$2"
out=$(cd "$2" && pwd)

cd "$(dirname "$0")/.."
root=$PWD

case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) host=aarch64-macos ;;
    Linux-x86_64) host=x86_64-linux-musl ;;
    *) host=none ;;
esac

archives=()
for target in aarch64-macos x86_64-linux-musl; do
    prefix=zig-out/release/$target
    echo "Building lh for $target"
    zig build -Doptimize=ReleaseSafe -Dtarget="$target" --prefix "$prefix"
    if [ "$target" = "$host" ]; then
        built=$("$prefix/bin/lh" version)
        [ "$built" = "lh $version" ] || fail "lh version printed \"$built\", not \"lh $version\""
    fi
    archive=lh-$version-$target.tar.gz
    # COPYFILE_DISABLE keeps macOS tar from adding ._ files.
    COPYFILE_DISABLE=1 tar -czf "$out/$archive" -C "$prefix/bin" lh -C "$root" LICENSE
    archives+=("$archive")
done
[ "$host" != none ] || echo "warning: no target runs here, so lh version was not checked" >&2

cd "$out"
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${archives[@]}" >SHA256SUMS
else
    shasum -a 256 "${archives[@]}" >SHA256SUMS
fi
echo "Release files in $out:"
ls -l "${archives[@]}" SHA256SUMS
