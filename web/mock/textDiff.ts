import type { DiffHunk, DiffLine, TextConflict } from "../src/api/types.ts";
import { highlight } from "./highlight.ts";

const CONTEXT_LINES = 3;

/** Lines with their line breaks. */
export function splitLines(text: string): string[] {
  return text === "" ? [] : text.split(/(?<=\n)/);
}

/** For each line of `a`, the same line in `b`, or -1. */
export function matchLines(a: readonly string[], b: readonly string[]): number[] {
  const width = b.length + 1;
  const lengths = new Uint32Array((a.length + 1) * width);
  const at = (i: number, j: number) => lengths[i * width + j] ?? 0;
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) {
      lengths[i * width + j] =
        a[i] === b[j] ? at(i + 1, j + 1) + 1 : Math.max(at(i + 1, j), at(i, j + 1));
    }
  }
  const matches = a.map(() => -1);
  for (let i = 0, j = 0; i < a.length && j < b.length;) {
    if (a[i] === b[j]) matches[i++] = j++;
    else if (at(i + 1, j) >= at(i, j + 1)) i++;
    else j++;
  }
  return matches;
}

export function diffHunks(before: string, after: string): DiffHunk[] {
  const lines = diffLines(splitLines(before), splitLines(after));
  const isNearChange = (i: number) =>
    lines
      .slice(Math.max(0, i - CONTEXT_LINES), i + CONTEXT_LINES + 1)
      .some((line) => line.kind !== "context");
  const hunks: DiffHunk[] = [];
  let current: DiffHunk | null = null;
  for (const [i, line] of lines.entries()) {
    if (!isNearChange(i)) {
      current = null;
      continue;
    }
    if (!current) hunks.push((current = { lines: [] }));
    current.lines.push(line);
  }
  return hunks;
}

function diffLines(before: readonly string[], after: readonly string[]): DiffLine[] {
  const matches = matchLines(before, after);
  const lines: DiffLine[] = [];
  let next = 0;
  const addUntil = (end: number) => {
    for (; next < end; next++) {
      const html = highlight(after[next] ?? "");
      lines.push({ kind: "added", oldNumber: null, newNumber: next + 1, html });
    }
  };
  for (const [i, text] of before.entries()) {
    const match = matches[i] ?? -1;
    const html = highlight(text);
    if (match === -1) {
      lines.push({ kind: "removed", oldNumber: i + 1, newNumber: null, html });
      continue;
    }
    addUntil(match);
    lines.push({ kind: "context", oldNumber: i + 1, newNumber: match + 1, html });
    next = match + 1;
  }
  addUntil(after.length);
  return lines;
}

type Segment = { kind: "merged"; text: string } | TextConflict;

/** A three-way merge: what only one side changed is merged, the rest is a conflict. */
export function mergeTexts(origin: string, branch: string, base: string): Segment[] {
  const [o, a, b] = [splitLines(origin), splitLines(branch), splitLines(base)];
  const [toA, toB] = [matchLines(o, a), matchLines(o, b)];
  const segments: Segment[] = [];
  const addMerged = (text: string) => {
    const last = segments.at(-1);
    if (last?.kind === "merged") last.text += text;
    else if (text !== "") segments.push({ kind: "merged", text });
  };

  let [i, j, k] = [0, 0, 0];
  for (let stable = 0; stable <= o.length; stable++) {
    const isEnd = stable === o.length;
    const nextA = isEnd ? a.length : (toA[stable] ?? -1);
    const nextB = isEnd ? b.length : (toB[stable] ?? -1);
    if (nextA === -1 || nextB === -1) continue;
    const before = o.slice(i, stable).join("");
    const ours = a.slice(j, nextA).join("");
    const theirs = b.slice(k, nextB).join("");
    if (ours === before || ours === theirs) addMerged(theirs);
    else if (theirs === before) addMerged(ours);
    else {
      const conflict = { line: j + 1, branch: ours, base: theirs, origin: before };
      segments.push({ kind: "conflict", ...conflict });
    }
    if (!isEnd) addMerged(o[stable] ?? "");
    [i, j, k] = [stable + 1, nextA + 1, nextB + 1];
  }
  return segments;
}
