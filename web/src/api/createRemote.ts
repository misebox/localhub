import { createMemo, useContext, type Accessor } from "solid-js";
import { apiPath } from "../project.ts";
import { getJson } from "./client.ts";
import { RevisionContext } from "./revision.ts";

/** What the server has at `path`, read again when its data changes. The same answer keeps the value. */
export function createRemote<T>(path: Accessor<string>): Accessor<T> {
  const revision = useContext(RevisionContext);
  const text = createMemo(async () => {
    revision();
    // Read here, so that another project's page reads again.
    return JSON.stringify(await getJson<T>(apiPath(path())));
  });
  return createMemo(() => JSON.parse(text()) as T);
}
