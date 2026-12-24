import { expect, test } from "bun:test";
import type { DiffHunk, DiffLine } from "../api/types.ts";
import {
  expand,
  expandersOf,
  findGaps,
  hiddenCount,
  NONE_SHOWN,
  shownLines,
  STEP,
} from "./gaps.ts";

const context = (oldNumber: number, newNumber: number): DiffLine => ({
  kind: "context",
  oldNumber,
  newNumber,
  html: "",
});
const added = (newNumber: number): DiffLine => ({
  kind: "added",
  oldNumber: null,
  newNumber,
  html: "",
});
const removed = (oldNumber: number): DiffLine => ({
  kind: "removed",
  oldNumber,
  newNumber: null,
  html: "",
});

// Old 10-16 became new 10-17 (one added), old 50-56 became new 51-55 (two removed).
const first = [context(10, 10), context(11, 11), context(12, 12), added(13)];
const second = [context(50, 51), context(51, 52), context(52, 53), removed(53), removed(54)];
const hunks: DiffHunk[] = [
  { lines: [...first, context(13, 14), context(14, 15), context(15, 16)] },
  { lines: [...second, context(55, 54), context(56, 55), context(57, 56)] },
];

test("gaps lie before, between and after the hunks, with the offset of their old numbers", () => {
  expect(findGaps(hunks, null)).toEqual([
    { first: 1, last: 9, offset: 0, header: "@@ -10,6 +10,7 @@" },
    { first: 17, last: 50, offset: -1, header: "@@ -50,8 +51,6 @@" },
    { first: 57, last: null, offset: 1, header: null },
  ]);
  expect(findGaps(hunks, 60).at(-1)?.last).toBe(60);
});

test("the last gap is empty when the last hunk has fewer trailing lines than git keeps", () => {
  const atEnd: DiffHunk[] = [{ lines: [context(1, 1), removed(2), added(2)] }];
  expect(findGaps(atEnd, null)).toEqual([
    { first: 1, last: 0, offset: 0, header: "@@ -1,2 +1,2 @@" },
    { first: 3, last: 2, offset: 0, header: null },
  ]);
});

test("an added or deleted file has no hidden lines", () => {
  const addedFile = findGaps([{ lines: [added(1), added(2)] }], null);
  const deletedFile = findGaps([{ lines: [removed(1), removed(2)] }], null);
  for (const gaps of [addedFile, deletedFile]) {
    expect(gaps.map((gap) => hiddenCount(gap, NONE_SHOWN))).toEqual([0, 0]);
  }
  expect(deletedFile[0]?.header).toBe("@@ -1,2 +0,0 @@");
});

test("the expanders depend on the gap's place and size", () => {
  const big = { first: 1, last: 100, offset: 0, header: null };
  expect(expandersOf(0, 3, big, NONE_SHOWN)).toEqual(["up"]);
  expect(expandersOf(1, 3, big, NONE_SHOWN)).toEqual(["down", "up"]);
  expect(expandersOf(2, 3, big, NONE_SHOWN)).toEqual(["down"]);
  expect(expandersOf(2, 3, { ...big, last: null }, NONE_SHOWN)).toEqual(["down"]);
  expect(expandersOf(1, 3, big, { top: 40, bottom: 40 })).toEqual(["all"]);
  expect(expandersOf(1, 3, big, { top: 60, bottom: 40 })).toEqual([]);
});

test("a click shows STEP more lines at one end, or all the rest", () => {
  const gap = { first: 17, last: 70, offset: -1, header: null };
  const down = expand(gap, NONE_SHOWN, "down");
  expect(down).toEqual({ top: STEP, bottom: 0 });
  const up = expand(gap, down, "up");
  expect(up).toEqual({ top: STEP, bottom: STEP });
  expect(expand(gap, up, "all")).toEqual({ top: 54 - STEP, bottom: STEP });
  expect(expand(gap, { top: 0, bottom: 50 }, "up")).toEqual({ top: 0, bottom: 54 });
});

test("shown lines carry both numbers and the new file's lines", () => {
  const lines = Array.from({ length: 30 }, (_, i) => `line ${i + 1}`);
  const gap = { first: 5, last: 12, offset: 2, header: null };
  const { top, bottom } = shownLines(gap, { top: 2, bottom: 1 }, lines);
  expect(top).toEqual([
    { kind: "context", oldNumber: 7, newNumber: 5, html: "line 5" },
    { kind: "context", oldNumber: 8, newNumber: 6, html: "line 6" },
  ]);
  expect(bottom).toEqual([{ kind: "context", oldNumber: 14, newNumber: 12, html: "line 12" }]);
  const all = shownLines(gap, { top: 3, bottom: 5 }, lines);
  const numbers = [...all.top, ...all.bottom].map((line) => line.newNumber);
  expect(numbers).toEqual([5, 6, 7, 8, 9, 10, 11, 12]);
});
