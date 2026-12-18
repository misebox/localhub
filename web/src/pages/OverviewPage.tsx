import { createMemo, createSignal, Errored, isPending, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Command, IssueSummary, ItemKind, ProposalSummary, Triggers } from "../api/types.ts";
import { JobSummary } from "../commands/JobSummary.tsx";
import { ShortcutButtons } from "../commands/RunControls.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { ACTIVE_PROPOSAL_COLUMNS, ISSUE_COLUMNS } from "../lists/columns.tsx";
import { createItemList } from "../lists/createItemList.ts";
import { LISTS, markSortable, parseListQuery, sortBy, type ListQuery } from "../lists/listQuery.ts";
import { itemHref } from "../paths.ts";
import { to } from "../project.ts";
import { Alert, Skeleton, Table, type Column } from "../ui";

// Outside the page, so that coming back to it keeps the order.
const orders = { issue: createOrder("issue"), proposal: createOrder("proposal") };

function createOrder(kind: ItemKind) {
  return createSignal<ListQuery>({
    ...parseListQuery(kind, ""),
    state: "active",
    sort: "updatedAt",
  });
}

export function OverviewPage() {
  return (
    <>
      <div class="title-bar">
        <PageTitle text="Overview" />
        <Errored fallback={null}>
          <Loading>
            <Shortcuts />
          </Loading>
        </Errored>
      </div>
      <Errored fallback={null}>
        <Loading>
          <FailedAfterMerge />
        </Loading>
      </Errored>
      <ActiveItems kind="proposal" title="Proposals" columns={ACTIVE_PROPOSAL_COLUMNS} />
      <ActiveItems kind="issue" title="Issues" columns={ISSUE_COLUMNS} />
    </>
  );
}

function Shortcuts() {
  const list = createRemote<{ commands: Command[] }>(() => "/api/commands");
  return <ShortcutButtons commands={list().commands} />;
}

/** The last After Merge, if it failed. */
function FailedAfterMerge() {
  const triggers = createRemote<Triggers>(() => "/api/triggers");
  const failed = () => {
    const job = triggers().afterMerge.latest;
    return job && (job.state === "failed" || job.state === "interrupted") ? job : null;
  };
  return (
    <Show when={failed()}>
      {(job) => (
        <Alert variant="danger">
          <p>
            After Merge of <a href={itemHref(job().proposal ?? 0)}>#{job().proposal}</a>{" "}
            {job().state}.
          </p>
          <JobSummary job={job()} />
        </Alert>
      )}
    </Show>
  );
}

interface ActiveItemsProps<T extends IssueSummary | ProposalSummary> {
  kind: T["kind"];
  title: string;
  columns: readonly Column<T>[];
}

function ActiveItems<T extends IssueSummary | ProposalSummary>(props: ActiveItemsProps<T>) {
  const query = () => orders[props.kind][0]();
  const sort = (column: string) => {
    const [current, setCurrent] = orders[props.kind];
    setCurrent(sortBy(props.kind, current(), column));
  };
  const list = createItemList<T>(() => props.kind, query);
  const columns = createMemo(() => markSortable(props.kind, props.columns));
  return (
    <section>
      <h2>
        <a href={to(LISTS[props.kind].path)}>{props.title}</a>
      </h2>
      <Loading fallback={<Skeleton height="8rem" />}>
        <div aria-busy={isPending(() => list.items) ? "true" : "false"}>
          <Show
            when={list.items.length > 0}
            fallback={<p class="muted">No active {props.title.toLowerCase()}</p>}
          >
            <Table
              aria-label={props.title}
              columns={columns()}
              data={list.items}
              sortKey={query().sort}
              sortDirection={query().dir}
              onSort={sort}
            />
          </Show>
        </div>
      </Loading>
    </section>
  );
}
