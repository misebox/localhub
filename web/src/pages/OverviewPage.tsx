import { createMemo, Loading, Show } from "solid-js";
import type { IssueSummary, ProposalSummary } from "../api/types.ts";
import { PageTitle } from "../components/PageTitle.tsx";
import { ACTIVE_PROPOSAL_COLUMNS, ISSUE_COLUMNS } from "../lists/columns.tsx";
import { createItemList } from "../lists/createItemList.ts";
import { LISTS, type ListQuery } from "../lists/listQuery.ts";
import { Skeleton, Table, type Column } from "../ui";

const ACTIVE_NEWEST_FIRST: Partial<ListQuery> = {
  state: "active",
  sort: "updatedAt",
  dir: "desc",
};

export function OverviewPage() {
  return (
    <>
      <PageTitle text="Overview" />
      <ActiveItems kind="proposal" title="Proposals" columns={ACTIVE_PROPOSAL_COLUMNS} />
      <ActiveItems kind="issue" title="Issues" columns={ISSUE_COLUMNS} />
    </>
  );
}

interface ActiveItemsProps<T extends IssueSummary | ProposalSummary> {
  kind: T["kind"];
  title: string;
  columns: readonly Column<T>[];
}

function ActiveItems<T extends IssueSummary | ProposalSummary>(props: ActiveItemsProps<T>) {
  const list = createItemList<T>(
    () => props.kind,
    () => ACTIVE_NEWEST_FIRST,
  );
  const columns = createMemo(() => [...props.columns]);
  return (
    <section>
      <h2>
        <a href={LISTS[props.kind].path}>{props.title}</a>
      </h2>
      <Loading fallback={<Skeleton height="8rem" />}>
        <Show
          when={list.items.length > 0}
          fallback={<p class="muted">No active {props.title.toLowerCase()}</p>}
        >
          <Table aria-label={props.title} columns={columns()} data={list.items} />
        </Show>
      </Loading>
    </section>
  );
}
