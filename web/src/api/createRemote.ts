import { createMemo, useContext, type Accessor } from "solid-js";
import { getJson } from "./client.ts";
import { RevisionContext } from "./revision.ts";

/** What the server has at `path`, read again when its data changes. The same answer keeps the value. */
export function createRemote<T>(path: Accessor<string>): Accessor<T> {
  const revision = useContext(RevisionContext);
  const text = createMemo(async () => {
    revision();
    return JSON.stringify(await getJson<T>(path()));
  });
  return createMemo(() => JSON.parse(text()) as T);
}
