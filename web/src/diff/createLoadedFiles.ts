import { createMemo, createSignal, type Accessor } from "solid-js";
import { getJson } from "../api/client.ts";
import type { FileDiff } from "../api/types.ts";

export interface LoadedFiles {
  /** The files, with each one loaded in place of its folded one. */
  files: Accessor<readonly FileDiff[]>;
  /** Asks the diff at `path` for the whole diff of one file. */
  load: (filePath: string) => Promise<void>;
}

/** The files of the diff at `path`; a folded one can be loaded on its own. A new answer drops the loaded ones. */
export function createLoadedFiles(
  path: Accessor<string>,
  files: Accessor<readonly FileDiff[]>,
): LoadedFiles {
  const [loaded, setLoaded] = createSignal<ReadonlyMap<string, FileDiff>>(() => {
    void files();
    return new Map();
  });
  return {
    files: createMemo(() => files().map((file) => loaded().get(file.path) ?? file)),
    async load(filePath) {
      const separator = path().includes("?") ? "&" : "?";
      const search = new URLSearchParams({ path: filePath });
      const answer = await getJson<{ files: FileDiff[] }>(`${path()}${separator}${search}`);
      const [file] = answer.files;
      if (file) setLoaded(new Map([...loaded(), [filePath, file]]));
    },
  };
}
