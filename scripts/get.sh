#!/bin/sh
# Download a released lh and install it to <prefix>/bin/lh (default prefix: ~/.local).
# Usage: curl -fsSL https://raw.githubusercontent.com/misebox/localhub/main/scripts/get.sh | sh
#        sh get.sh [--version vX.Y.Z] [--prefix <dir>]
#
# LH_DOWNLOAD_URL replaces the URL the release files are downloaded from.

set -eu

repo=https://github.com/misebox/localhub

fail() {
    echo "error: $*" >&2
    exit 1
}

version=latest
prefix="$HOME/.local"
while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            [ $# -ge 2 ] || fail "--version needs a version, e.g. v0.13.2"
            version=$2
            shift 2
            ;;
        --prefix)
            [ $# -ge 2 ] || fail "--prefix needs a directory"
            prefix=$2
            shift 2
            ;;
        *) fail "unknown argument: $1 (usage: get.sh [--version vX.Y.Z] [--prefix <dir>])" ;;
    esac
done

case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) target=aarch64-macos ;;
    Linux-x86_64) target=x86_64-linux-musl ;;
    *) fail "no released lh for $(uname -s) $(uname -m). Build it from source with scripts/install.sh: $repo#build-from-source" ;;
esac

if [ "$version" = latest ]; then
    base=${LH_DOWNLOAD_URL:-$repo/releases/latest/download}
else
    base=${LH_DOWNLOAD_URL:-$repo/releases/download/$version}
fi

if command -v curl >/dev/null 2>&1; then
    download() { curl -fsSL -o "$2" "$1"; }
elif command -v wget >/dev/null 2>&1; then
    download() { wget -q -O "$2" "$1"; }
else
    fail "curl or wget is needed"
fi

if command -v sha256sum >/dev/null 2>&1; then
    sha256() { sha256sum "$1"; }
elif command -v shasum >/dev/null 2>&1; then
    sha256() { shasum -a 256 "$1"; }
else
    fail "sha256sum or shasum is needed"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 130' INT TERM

download "$base/SHA256SUMS" "$tmp/SHA256SUMS" || fail "cannot download $base/SHA256SUMS"
# The archive name has the version, which "latest" does not say: take it from SHA256SUMS.
archive=$(awk -v t="$target" '$2 ~ "^lh-.*-" t "\\.tar\\.gz$" { print $2 }' "$tmp/SHA256SUMS")
[ -n "$archive" ] || fail "no $target archive in $base/SHA256SUMS"
download "$base/$archive" "$tmp/$archive" || fail "cannot download $base/$archive"

want=$(awk -v a="$archive" '$2 == a { print $1 }' "$tmp/SHA256SUMS")
got=$(cd "$tmp" && sha256 "$archive" | awk '{ print $1 }')
[ "$got" = "$want" ] || fail "checksum mismatch for $archive (expected $want, got $got)"

mkdir "$tmp/x"
tar -xzf "$tmp/$archive" -C "$tmp/x" lh
mkdir -p "$prefix/bin"
prefix=$(cd "$prefix" && pwd)
installed="$prefix/bin/lh"
# Install through a temporary name so a running lh is not overwritten in place.
cp "$tmp/x/lh" "$installed.new"
chmod 755 "$installed.new"
mv -f "$installed.new" "$installed"

echo "Installed $installed"
"$installed" version

# Warn if a shell would run another lh, or none.
found=$(command -v lh 2>/dev/null || true)
if [ -z "$found" ]; then
    echo "warning: $prefix/bin is not on PATH. Add it, or the Claude Code hooks cannot run lh." >&2
elif [ "$found" != "$installed" ]; then
    echo "warning: \`lh\` runs $found, not $installed. Fix the PATH order." >&2
fi
