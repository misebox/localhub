import type { DiffHunk, DiffLine } from "../api/types.ts";

/** How many lines one click shows. */
export const STEP = 20;
/** The unchanged lines git keeps around a change. */
const CONTEXT = 3;

/** Unchanged lines a diff leaves out: before a hunk, or after the last one. */
export interface Gap {
  /** Its first line in the new file. */
  first: number;
  /** Its last line in the new file; null if it runs to the end of a file not read yet. */
  last: number | null;
  /** The old line number minus the new one. */
  offset: number;
  /** The header of the hunk after it; null after the last hunk. */
  header: string | null;
}

/** How many lines of a gap are shown at its top and at its bottom. */
export interface Shown {
  top: number;
  bottom: number;
}

export type Expander = "down" | "up" | "all";

export const NONE_SHOWN: Shown = { top: 0, bottom: 0 };

/** The gap before each hunk, then the one after the last. `length` is the lines of the new file, if read. */
export function findGaps(hunks: readonly DiffHunk[], length: number | null): Gap[] {
  const gaps: Gap[] = [];
  let next = 1;
  let offset = 0;
  for (const hunk of hunks) {
    const olds = hunk.lines.flatMap((line) => line.oldNumber ?? []);
    const news = hunk.lines.flatMap((line) => line.newNumber ?? []);
    const newStart = news[0] ?? (olds[0] ?? 1) - offset;
    const oldStart = olds[0] ?? newStart + offset;
    const header = `@@ -${start(oldStart, olds.length)},${olds.length} +${start(newStart, news.length)},${news.length} @@`;
    gaps.push({ first: next, last: newStart - 1, offset: oldStart - newStart, header });
    next = newStart + news.length;
    offset = oldStart + olds.length - next;
  }
  // Git keeps CONTEXT lines after the last change unless the file ends first.
  const isAtEnd = trailingContext(hunks.at(-1)) < CONTEXT;
  gaps.push({ first: next, last: length ?? (isAtEnd ? next - 1 : null), offset, header: null });
  return gaps;
}

/** How many lines of the gap are hidden; Infinity if its end is not known. */
export function hiddenCount(gap: Gap, shown: Shown): number {
  if (gap.last === null) return Infinity;
  return Math.max(0, gap.last - gap.first + 1 - shown.top - shown.bottom);
}

/** The buttons of the gap at `index` of `count`: down shows lines under the hunk above, up those over the hunk below. */
export function expandersOf(index: number, count: number, gap: Gap, shown: Shown): Expander[] {
  const hidden = hiddenCount(gap, shown);
  if (hidden === 0) return [];
  if (hidden <= STEP) return ["all"];
  if (index === 0) return ["up"];
  if (index === count - 1) return ["down"];
  return ["down", "up"];
}

/** What the gap shows after a click on `expander`. */
export function expand(gap: Gap, shown: Shown, expander: Expander): Shown {
  const hidden = hiddenCount(gap, shown);
  const more = expander === "all" ? hidden : Math.min(STEP, hidden);
  return expander === "up"
    ? { top: shown.top, bottom: shown.bottom + more }
    : { top: shown.top + more, bottom: shown.bottom };
}

/** The shown lines at the top and bottom of the gap, from the highlighted lines of the new file. */
export function shownLines(
  gap: Gap,
  shown: Shown,
  lines: readonly string[],
): { top: DiffLine[]; bottom: DiffLine[] } {
  const last = gap.last ?? lines.length;
  const lineAt = (newNumber: number): DiffLine => ({
    kind: "context",
    oldNumber: newNumber + gap.offset,
    newNumber,
    html: lines[newNumber - 1] ?? "",
  });
  return {
    top: range(gap.first, Math.min(last, gap.first + shown.top - 1)).map(lineAt),
    bottom: range(Math.max(gap.first + shown.top, last - shown.bottom + 1), last).map(lineAt),
  };
}

function trailingContext(hunk: DiffHunk | undefined): number {
  const lines = hunk?.lines ?? [];
  const change = lines.findLastIndex((line) => line.kind !== "context");
  return lines.length - 1 - change;
}

/** Where git puts a side's start: the line before when the side has no lines. */
function start(first: number, count: number): number {
  return count === 0 ? first - 1 : first;
}

function range(first: number, last: number): number[] {
  return Array.from({ length: Math.max(0, last - first + 1) }, (_, i) => first + i);
}
