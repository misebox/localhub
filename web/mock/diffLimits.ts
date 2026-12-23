/** Large and generated files without their lines, as src/api/diffs.zig leaves them out. */

import type { DiffFold, FileDiff } from "../src/api/types.ts";
import { RequestError } from "./errors.ts";
import { matches } from "./glob.ts";

const MAX_FILE_CHANGES = 1000;
const MAX_FILE_BYTES = 100 * 1024;
const MAX_TOTAL_LINES = 20_000;
const MAX_LOADED_LINES = 20_000;
const MAX_LOADED_BYTES = 2 * 1024 * 1024;

const GENERATED = [
  "**/__generated__/**",
  "**/dist/**",
  "**/vendor/**",
  "**/node_modules/**",
  "**/*.lock",
  "**/package-lock.json",
  "**/pnpm-lock.yaml",
  "**/go.sum",
  "**/*_pb.js",
  "**/*_pb.d.ts",
  "**/*.pb.go",
  "**/*.min.js",
  "**/*.min.css",
  "**/*.map",
];

interface Size {
  lines: number;
  changes: number;
  bytes: number;
}

/** Without `path`: all files, folded where the limits say. With it: only that file, folded only if huge. */
export function foldFiles(files: readonly FileDiff[], path: string | null): FileDiff[] {
  if (path !== null) {
    const file = files.find((candidate) => candidate.path === path);
    if (!file) throw new RequestError(404, "not_found", `the diff has no file ${path}`);
    return [isHuge(sizeOf(file)) ? fold(file, "huge") : file];
  }
  let shown = 0;
  return files.map((file) => {
    const size = sizeOf(file);
    const folded = foldOf(size, matches(GENERATED, file.path), shown);
    if (folded !== null) return fold(file, folded);
    shown += size.lines;
    return file;
  });
}

function foldOf(size: Size, isGenerated: boolean, shown: number): DiffFold | null {
  if (size.lines === 0) return null;
  if (isHuge(size)) return "huge";
  if (isGenerated) return "generated";
  if (size.changes > MAX_FILE_CHANGES || size.bytes > MAX_FILE_BYTES) return "large";
  if (shown + size.lines > MAX_TOTAL_LINES) return "total";
  return null;
}

function sizeOf(file: FileDiff): Size {
  const lines = file.hunks.flatMap((hunk) => hunk.lines);
  return {
    lines: lines.length,
    changes: lines.filter((line) => line.kind !== "context").length,
    bytes: lines.reduce((total, line) => total + line.html.length, 0),
  };
}

function isHuge(size: Size): boolean {
  return size.lines > MAX_LOADED_LINES || size.bytes > MAX_LOADED_BYTES;
}

function fold(file: FileDiff, folded: DiffFold): FileDiff {
  return { ...file, folded, hunks: [] };
}
