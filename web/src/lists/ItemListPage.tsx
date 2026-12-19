import { useLocation, useNavigate } from "@solidjs/router";
import { createMemo, createProjection, createSignal, isPending, Loading, Show } from "solid-js";
import { ISSUE_TYPES, type IssueSummary, type ProposalSummary } from "../api/types.ts";
import { PageTitle } from "../components/PageTitle.tsx";
import { formatCount } from "../format.ts";
import { to } from "../project.ts";
import {
  EmptyState,
  Pagination,
  SearchField,
  SegmentedControl,
  Select,
  Skeleton,
  Table,
  type Column,
  type SegmentedControlOption,
} from "../ui";
import { createItemList } from "./createItemList.ts";
import {
  listHref,
  LISTS,
  markSortable,
  parseListQuery,
  sortBy,
  STATES,
  type ListQuery,
} from "./listQuery.ts";
import { LabelFilter } from "./LabelFilter.tsx";
import { ViewToggle } from "./ViewToggle.tsx";

const VERDICT_OPTIONS = [
  { value: "", label: "Any verdict" },
  { value: "approved", label: "Approved" },
  { value: "changes_requested", label: "Changes requested" },
  { value: "none", label: "No verdict" },
];

const TYPE_OPTIONS = [
  { value: "", label: "Any type" },
  ...ISSUE_TYPES.map((type) => ({ value: type, label: type })),
  { value: "none", label: "No type" },
];

interface ItemListPageProps<T extends IssueSummary | ProposalSummary> {
  kind: T["kind"];
  title: string;
  columns: readonly Column<T>[];
  /** Puts the items in the order of the tree view, if the list has one. */
  toTree?: (items: readonly T[]) => T[];
}

export function ItemListPage<T extends IssueSummary | ProposalSummary>(
  props: ItemListPageProps<T>,
) {
  const location = useLocation();
  const navigate = useNavigate();

  const query = createMemo(() => parseListQuery(props.kind, location.search));
  const list = createItemList<T>(() => props.kind, query);
  const [draft, setDraft] = createSignal(() => query().q);

  const stateOptions = createProjection<SegmentedControlOption[]>(
    () =>
      STATES.map((state) => ({
        value: state,
        label: `${capitalize(state)} ${list.counts[state]}`,
      })),
    [],
    { key: "value" },
  );
  const rows = createMemo(() =>
    query().view === "tree" && props.toTree ? props.toTree(list.items) : list.items,
  );
  const columns = createMemo(() => markSortable(props.kind, props.columns));

  const show = (change: Partial<ListQuery>) =>
    navigate(to(listHref(props.kind, { ...query(), page: 1, ...change })), { scroll: false });

  return (
    <>
      <div class="title-bar">
        <PageTitle text={props.title} />
        <a
          class="so-button so-button--primary so-button--md"
          href={to(props.kind === "issue" ? "/issues/new" : "/proposals/new")}
        >
          New {props.kind}
        </a>
      </div>
      <Loading fallback={<Skeleton height="12rem" />}>
        <div class="listbar">
          <SegmentedControl
            label="State"
            value={query().state}
            options={stateOptions}
            onChange={(state) => show({ state })}
          />
          <div class="filters">
            <Show when={LISTS[props.kind].verdicts.length > 0}>
              <Select
                aria-label="Verdict"
                value={query().verdict}
                options={VERDICT_OPTIONS}
                onChange={(verdict) => show({ verdict })}
              />
            </Show>
            <Show when={LISTS[props.kind].types.length > 0}>
              <Select
                aria-label="Type"
                value={query().type}
                options={TYPE_OPTIONS}
                onChange={(type) => show({ type })}
              />
            </Show>
            <Show when={props.kind === "issue"}>
              <LabelFilter chosen={query().labels} onChange={(labels) => show({ labels })} />
            </Show>
            <SearchField
              aria-label="Search titles"
              placeholder="Search titles"
              value={draft()}
              onInput={setDraft}
              onSearch={(q) => show({ q })}
              onClear={() => show({ q: "" })}
            />
            <Show when={props.toTree}>
              <ViewToggle view={query().view} onChange={(view) => show({ view })} />
            </Show>
          </div>
        </div>
        <div aria-busy={isPending(() => list.items) ? "true" : "false"}>
          <Show
            when={list.items.length > 0}
            fallback={<EmptyState title={`No ${props.title.toLowerCase()} match`} />}
          >
            <Table
              class={`${props.kind}-list`}
              aria-label={props.title}
              columns={columns()}
              data={rows()}
              sortKey={query().sort}
              sortDirection={query().dir}
              onSort={(column) => show(sortBy(props.kind, query(), column))}
            />
          </Show>
        </div>
        <footer class="list-footer">
          <span class="muted">{formatCount(list.total, props.kind)}</span>
          <Show when={list.total > list.perPage}>
            <Pagination
              showPages
              page={list.page}
              totalPages={Math.ceil(list.total / list.perPage)}
              onChange={(page) => show({ page })}
            />
          </Show>
        </footer>
      </Loading>
    </>
  );
}

function capitalize(word: string): string {
  return word.charAt(0).toUpperCase() + word.slice(1);
}
