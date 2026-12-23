import { expect, test } from "bun:test";
import type { CommentPosition, FileDiff } from "../api/types.ts";
import { testComment } from "./testData.ts";
import { lineKey, placeThreads } from "./threadPlaces.ts";
import { listThreads, type Thread } from "./timeline.ts";

const file = (path: string, newNumbers: number[], oldPath: string | null = null): FileDiff => ({
  path,
  oldPath,
  change: "modified",
  blob: "b",
  isBinary: false,
  addedCount: 0,
  removedCount: 0,
  folded: null,
  hunks: [
    {
      lines: newNumbers.map((newNumber) => ({
        kind: "context",
        oldNumber: newNumber,
        newNumber,
        html: "",
      })),
    },
  ],
});

const on = (path: string, currentLine: number | null): CommentPosition => ({
  path,
  line: 1,
  currentPath: currentLine === null ? null : path,
  currentLine,
  isOutdated: currentLine === null,
  excerpt: [],
});

const numbers = (threads: readonly Thread[] | undefined) => threads?.map(({ root }) => root.number);

test("threads stand under their line, or on top of their file if it is not shown", () => {
  const comments = [
    testComment(1, { position: on("b.ts", 2) }),
    testComment(2, { position: on("a.ts", 3) }),
    testComment(3, { position: on("a.ts", 90) }),
    testComment(4, { position: on("old.ts", null) }),
  ];
  const files = [file("a.ts", [2, 3]), file("b.ts", [2], "old.ts")];
  const places = placeThreads(listThreads({ comments, events: [] }), files);
  expect(numbers(places.shown)).toEqual([3, 2, 4, 1]);
  expect(numbers(places.onLine.get(lineKey("a.ts", 3)))).toEqual([2]);
  expect(numbers(places.onFile.get("a.ts"))).toEqual([3]);
  expect(numbers(places.onFile.get("b.ts"))).toEqual([4]);
  expect([...places.filesWithLineThreads]).toEqual(["a.ts", "b.ts"]);
});

test("unresolved threads outside the diff are counted apart", () => {
  const comments = [
    testComment(1),
    testComment(2, { isResolved: true }),
    testComment(3, { position: on("gone.ts", null) }),
  ];
  const places = placeThreads(listThreads({ comments, events: [] }), [file("a.ts", [1])]);
  expect(places.shown).toEqual([]);
  expect(numbers(places.unresolvedElsewhere)).toEqual([1, 3]);
});
