#!/usr/bin/env bash
# Release lh: bump the version, then build, test, commit, tag and push it.
# Usage: scripts/release.sh<major|minor|patch>
#
# build.zig.zon is the only place the version is written; `lh version` and
# .localhub/config read it at build time. Pushing the tag starts the release
# build on GitHub.

set -euo pipefail

usage() {
    echo "usage: $0 <major|minor|patch>" >&2
    exit 1
}

fail() {
    echo "error: $*" >&2
    exit 1
}

[ $# -eq 1 ] || usage
part=$1
case "$part" in
    major | minor | patch) ;;
    *) usage ;;
esac

cd "$(git rev-parse --show-toplevel)"
zon=build.zig.zon

# The release commit must contain only the version change.
[ "$(git branch --show-current)" = "main" ] || fail "switch to main first"
[ -z "$(git status --porcelain)" ] || fail "commit or stash your changes first"

current=$(sed -n 's/^    \.version = "\([0-9]*\.[0-9]*\.[0-9]*\)",$/\1/p' "$zon")
[ -n "$current" ] || fail "no .version = \"X.Y.Z\" line in $zon"

IFS=. read -r major minor patch <<EOF
$current
EOF
case "$part" in
    major) major=$((major + 1)); minor=0; patch=0 ;;
    minor) minor=$((minor + 1)); patch=0 ;;
    patch) patch=$((patch + 1)) ;;
esac
next="$major.$minor.$patch"
tag="v$next"

git rev-parse --verify --quiet "refs/tags/$tag" >/dev/null && fail "tag $tag already exists"

if command -v mise >/dev/null 2>&1; then
    zig=(mise exec -- zig)
else
    zig=(zig)
fi

echo "$current -> $next"

# Put build.zig.zon back if anything below fails or the script is stopped.
backup=$(mktemp "$zon.XXXXXX")
tmp=$(mktemp "$zon.XXXXXX")
cp "$zon" "$backup"
restore() {
    trap - ERR INT TERM
    rm -f "$tmp"
    mv "$backup" "$zon"
    echo "error: stopped; $zon is unchanged" >&2
}
trap restore ERR
trap 'restore; exit 130' INT TERM

awk -v next_version="$next" '
    /^    \.version = "[0-9]+\.[0-9]+\.[0-9]+",$/ && !done {
        print "    .version = \"" next_version "\","
        done = 1
        next
    }
    { print }
' "$zon" >"$tmp"
mv "$tmp" "$zon"

"${zig[@]}" build test
"${zig[@]}" build
built=$(zig-out/bin/lh version)
[ "$built" = "lh $next" ] || { echo "error: lh version printed: $built" >&2; false; }

git commit -q -m "Release $tag" -- "$zon"
git tag -a "$tag" -m "lh $next"

trap - ERR INT TERM
rm -f "$backup"

echo "Committed and tagged $tag."

# Both or neither: a tag must not reach GitHub without its commit on main.
push=(git push --atomic origin main "$tag")
"${push[@]}" || fail "not pushed; $tag is only here. To push it: ${push[*]}"
echo "Pushed main and $tag."
