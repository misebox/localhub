#!/usr/bin/env bash
# Builds the web pages. `zig build` runs it.
# Usage: scripts/build-web.sh <output directory> <dependency file>
set -euo pipefail

if ! command -v bun >/dev/null; then
  echo "Bun is needed to build the web pages: https://bun.sh" >&2
  exit 1
fi
mkdir -p "$1"
out=$(cd "$1" && pwd)
dep_file=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")

cd "$(dirname "$0")/../web"
bun install --frozen-lockfile --silent
bun run --silent build --outDir "$out" --emptyOutDir --logLevel warn

{
  printf 'web:'
  find "$PWD/src" "$PWD/index.html" "$PWD/package.json" "$PWD/bun.lock" "$PWD/vite.config.ts" -type f |
    while IFS= read -r file; do printf ' %s' "${file// /\\ }"; done
  echo
} >"$dep_file"
