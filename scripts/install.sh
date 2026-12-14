#!/usr/bin/env bash
# Build lh and install it to <prefix>/bin/lh (default prefix: ~/.local).
# Usage: scripts/install.sh [--prefix <dir>]
#
# Needs the Zig version in build.zig.zon (minimum_zig_version). If the zig on
# PATH is another version and mise is installed, mise runs the right one.

set -euo pipefail

fail() {
    echo "error: $*" >&2
    exit 1
}

prefix="$HOME/.local"
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)
            [ $# -ge 2 ] || fail "--prefix needs a directory"
            prefix=$2
            shift 2
            ;;
        *) fail "unknown argument: $1 (usage: $0 [--prefix <dir>])" ;;
    esac
done

cd "$(dirname "$0")/.."

want=$(sed -n 's/^    \.minimum_zig_version = "\(.*\)",$/\1/p' build.zig.zon)
[ -n "$want" ] || fail "no minimum_zig_version in build.zig.zon"

if command -v zig >/dev/null 2>&1 && [ "$(zig version)" = "$want" ]; then
    zig=(zig)
elif command -v mise >/dev/null 2>&1; then
    zig=(mise exec "zig@$want" -- zig)
else
    have=$(command -v zig >/dev/null 2>&1 && zig version || echo "none")
    fail "Zig $want is needed (found: $have). Install it from https://ziglang.org/download/ or with mise"
fi

echo "Building with Zig $want, installing to $prefix/bin/lh"
"${zig[@]}" build -Doptimize=ReleaseSafe --prefix "$prefix"

installed="$prefix/bin/lh"
"$installed" version

# Warn if a shell would run another lh, or none.
found=$(command -v lh 2>/dev/null || true)
if [ -z "$found" ]; then
    echo "warning: $prefix/bin is not on PATH. Add it, or the Claude Code hooks cannot run lh." >&2
elif [ "$found" != "$installed" ]; then
    echo "warning: \`lh\` runs $found, not $installed. Fix the PATH order." >&2
fi
