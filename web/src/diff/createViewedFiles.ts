import { createMemo, createSignal, type Accessor } from "solid-js";
import type { FileDiff } from "../api/types.ts";

export interface ViewedFiles {
  has: (file: FileDiff) => boolean;
  set: (file: FileDiff, isViewed: boolean) => void;
}

/** The files marked as viewed, kept in this browser. A file that changes loses its mark. */
export function createViewedFiles(name: Accessor<string>): ViewedFiles {
  const key = () => `viewed:${name()}`;
  const stored = createMemo(() => readBlobs(key()));
  const [blobs, setBlobs] = createSignal<Blobs>(() => stored());
  return {
    has: (file) => blobs()[file.path] === blobOf(file),
    set(file, isViewed) {
      const { [file.path]: _, ...others } = blobs();
      const next = isViewed ? { ...others, [file.path]: blobOf(file) } : others;
      localStorage.setItem(key(), JSON.stringify(next));
      setBlobs(next);
    },
  };
}

/** What each viewed file had in it, by path. */
type Blobs = Record<string, string>;

function blobOf(file: FileDiff): string {
  return file.blob ?? "deleted";
}

function readBlobs(key: string): Blobs {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(key) ?? "{}");
    return typeof value === "object" && value !== null ? (value as Blobs) : {};
  } catch {
    return {};
  }
}
