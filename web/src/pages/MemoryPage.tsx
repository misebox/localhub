import { createMemo, createSignal, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Pattern } from "../api/types.ts";
import { CopyButton } from "../components/CopyButton.tsx";
import { ProjectHeader } from "../components/ProjectHeader.tsx";
import { formatCount } from "../format.ts";
import { EmptyState, SearchField, Skeleton, Table, type Column } from "../ui";

const COLUMNS: Column<Pattern>[] = [
  { key: "id", header: "ID", nowrap: true, render: (_, { id }) => <span class="id">{id}</span> },
  {
    key: "pattern",
    header: "Pattern",
    render: (_, { id, pattern }) => (
      <span class="pattern-cell">
        <span class="pattern">{pattern}</span>
        <CopyButton text={() => pattern} label={`pattern ${id}`} />
      </span>
    ),
  },
  {
    key: "context",
    header: "Context",
    nowrap: true,
    render: (_, { context }) => <span class="tag">{context}</span>,
  },
  { key: "addedOn", header: "Added", align: "end", nowrap: true },
];

export function MemoryPage() {
  const memory = createRemote<{ patterns: Pattern[] }>(() => "/api/patterns");
  const [query, setQuery] = createSignal("");
  const found = createMemo(() => {
    const wanted = query().trim().toLowerCase();
    return memory().patterns.filter(({ id, pattern, context }) =>
      [id, pattern, context].some((text) => text.toLowerCase().includes(wanted)),
    );
  });

  return (
    <>
      <ProjectHeader tab="Memory" />
      <p class="muted">
        Notes of what was learned, written with <code>lh memory add</code>.
      </p>
      <Loading fallback={<Skeleton height="12rem" />}>
        <Show
          when={memory().patterns.length > 0}
          fallback={<EmptyState title="Nothing is recorded yet" />}
        >
          <div class="listbar">
            <span class="muted">{formatCount(found().length, "pattern")}</span>
            <div class="filters">
              <SearchField
                aria-label="Search patterns"
                placeholder="Search patterns"
                value={query()}
                onInput={setQuery}
              />
            </div>
          </div>
          <Show when={found().length > 0} fallback={<EmptyState title="No patterns match" />}>
            <Table aria-label="Patterns" columns={COLUMNS} data={found()} />
          </Show>
        </Show>
      </Loading>
    </>
  );
}
