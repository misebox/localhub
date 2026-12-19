import { createProjection, useContext, type Accessor } from "solid-js";
import { getJson } from "../api/client.ts";
import { RevisionContext } from "../api/revision.ts";
import type { IssueSummary, ItemList, ProposalSummary } from "../api/types.ts";
import { listApiPath, type ListQuery } from "./listQuery.ts";

/** The list `query` asks for. Rows keep their identity when it is read again. */
export function createItemList<T extends IssueSummary | ProposalSummary>(
  kind: Accessor<T["kind"]>,
  query: Accessor<Partial<ListQuery>>,
) {
  const revision = useContext(RevisionContext);
  const empty: ItemList<T> = {
    items: [],
    page: 1,
    perPage: 1,
    total: 0,
    counts: { open: 0, closed: 0, all: 0 },
  };
  return createProjection<ItemList<T>>(
    () => {
      revision();
      return getJson<ItemList<T>>(listApiPath(kind(), query()));
    },
    empty,
    { key: "id" },
  );
}
