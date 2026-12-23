import type { FileDiff } from "../api/types.ts";
import { isUnresolved, type Thread } from "./timeline.ts";

export interface ThreadPlaces {
  /** The threads in the diff, in the order they are shown. */
  shown: Thread[];
  /** Those whose line is not in the diff, by file. */
  onFile: Map<string, Thread[]>;
  /** The others, by `lineKey`. */
  onLine: Map<string, Thread[]>;
  /** The files of those in `onLine`. */
  filesWithLineThreads: Set<string>;
  /** Unresolved ones that are not about a file of the diff. */
  unresolvedElsewhere: Thread[];
}

export function lineKey(path: string, line: number): string {
  return `${line}:${path}`;
}

/** Finds where each thread stands in a diff up to the newest commit. */
export function placeThreads(threads: readonly Thread[], files: readonly FileDiff[]): ThreadPlaces {
  const placed = threads.map((thread) => ({ thread, ...findPlace(thread, files) }));
  const inDiff = placed
    .filter(({ fileIndex }) => fileIndex !== -1)
    .toSorted((a, b) => a.fileIndex - b.fileIndex || (a.line ?? 0) - (b.line ?? 0));
  const pathOf = (index: number) => files[index]?.path ?? "";
  const onLine = inDiff.filter(({ line }) => line !== null);
  return {
    shown: inDiff.map(({ thread }) => thread),
    onFile: groupThreads(
      inDiff.filter(({ line }) => line === null),
      ({ fileIndex }) => pathOf(fileIndex),
    ),
    onLine: groupThreads(onLine, ({ fileIndex, line }) => lineKey(pathOf(fileIndex), line ?? 0)),
    filesWithLineThreads: new Set(onLine.map(({ fileIndex }) => pathOf(fileIndex))),
    unresolvedElsewhere: placed
      .filter(({ thread, fileIndex }) => fileIndex === -1 && isUnresolved(thread))
      .map(({ thread }) => thread),
  };
}

interface Place {
  /** -1 if the diff does not have the file. */
  fileIndex: number;
  /** Null if the diff does not show the line. */
  line: number | null;
}

function findPlace({ root }: Thread, files: readonly FileDiff[]): Place {
  const { position } = root;
  if (!position) return { fileIndex: -1, line: null };
  const path = position.currentPath ?? position.path;
  const fileIndex = files.findIndex((file) => file.path === path || file.oldPath === path);
  const isLineShown = files[fileIndex]?.hunks.some(({ lines }) =>
    lines.some((line) => line.newNumber !== null && line.newNumber === position.currentLine),
  );
  return { fileIndex, line: isLineShown ? position.currentLine : null };
}

function groupThreads<T extends { thread: Thread }>(
  placed: readonly T[],
  keyOf: (entry: T) => string,
): Map<string, Thread[]> {
  const groups = Map.groupBy(placed, keyOf);
  return new Map([...groups].map(([key, group]) => [key, group.map(({ thread }) => thread)]));
}
