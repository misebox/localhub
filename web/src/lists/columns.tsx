import { For, Show } from "solid-js";
import type { IssueSummary, ProposalSummary } from "../api/types.ts";
import { BranchLink } from "../components/BranchLink.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { formatMinute } from "../format.ts";
import type { Column } from "../ui";

type Summary = IssueSummary | ProposalSummary;

const idColumn: Column<Summary> = {
  key: "id",
  header: "#",
  nowrap: true,
  render: (_, item) => <span class="id">#{item.id}</span>,
};

const updatedColumn: Column<Summary> = {
  key: "updatedAt",
  header: "Last updated",
  align: "end",
  nowrap: true,
  render: (_, item) => <time datetime={item.updatedAt}>{formatMinute(item.updatedAt)}</time>,
};

function TitleLink(props: { item: Summary }) {
  return (
    <a class="row-link" href={`/${props.item.id}`}>
      {props.item.title}
    </a>
  );
}

function ItemLinks(props: { ids: readonly number[] }) {
  return (
    <span class="item-links">
      <For each={props.ids}>{(id) => <a href={`/${id}`}>#{id}</a>}</For>
    </span>
  );
}

export const ISSUE_COLUMNS: readonly Column<IssueSummary>[] = [
  idColumn,
  {
    key: "title",
    header: "Title",
    render: (_, issue) => (
      <>
        <TitleLink item={issue} />
        <Show when={issue.waitsFor.length > 0}>
          <span class="muted">
            {" "}
            waits for <ItemLinks ids={issue.waitsFor} />
          </span>
        </Show>
      </>
    ),
  },
  { key: "state", header: "State", render: (_, issue) => <StateLabel state={issue.state} /> },
  {
    key: "branches",
    header: "Branches",
    render: (_, issue) => (
      <span class="branches">
        <For each={issue.branches}>{(branch) => <BranchLink branch={branch} />}</For>
      </span>
    ),
  },
  updatedColumn,
];

export const PROPOSAL_COLUMNS: readonly Column<ProposalSummary>[] = [
  idColumn,
  {
    key: "title",
    header: "Title",
    render: (_, proposal) => (
      <>
        <TitleLink item={proposal} />
        <Show when={proposal.mergeability === "conflicting"}>
          {" "}
          <StateLabel state="conflicts" />
        </Show>
      </>
    ),
  },
  {
    key: "state",
    header: "State",
    render: (_, proposal) => <StateLabel state={proposal.state} />,
  },
  {
    key: "verdict",
    header: "Verdict",
    render: (_, proposal) => (
      <Show when={proposal.verdict}>{(verdict) => <StateLabel state={verdict()} />}</Show>
    ),
  },
  {
    key: "unresolvedCount",
    header: "Unresolved",
    align: "end",
    render: (_, proposal) => (
      <Show when={proposal.unresolvedCount > 0}>
        <span class="count">{proposal.unresolvedCount}</span>
      </Show>
    ),
  },
  {
    key: "issues",
    header: "Issues",
    render: (_, proposal) => <ItemLinks ids={proposal.issues} />,
  },
  updatedColumn,
];
