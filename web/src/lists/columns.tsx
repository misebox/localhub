import { For, Show } from "solid-js";
import type { IssueSummary, ProposalSummary } from "../api/types.ts";
import { Age } from "../components/Age.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import type { Column } from "../ui";
import { nextStep } from "./nextStep.ts";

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
  // Above the row's link, as the age has text on hover; so it is a link too.
  render: (_, item) => (
    <a href={`/${item.id}`} tabindex={-1}>
      <Age at={item.updatedAt} />
    </a>
  ),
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

function Next(props: { item: ProposalSummary }) {
  const step = () => nextStep(props.item);
  return (
    <Show when={step().href} fallback={<span class="muted">{step().label}</span>}>
      {(href) => (
        <a class="next-step" href={href()}>
          {step().label}
        </a>
      )}
    </Show>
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

const issuesColumn: Column<ProposalSummary> = {
  key: "issues",
  header: "Issues",
  render: (_, proposal) => <ItemLinks ids={proposal.issues} />,
};

/** Those of the overview, which only has active proposals. */
export const ACTIVE_PROPOSAL_COLUMNS: readonly Column<ProposalSummary>[] = [
  idColumn,
  {
    key: "title",
    header: "Title",
    render: (_, proposal) => (
      <>
        <TitleLink item={proposal} />
        <Show when={proposal.state === "draft"}>
          {" "}
          <StateLabel state="draft" />
        </Show>
      </>
    ),
  },
  { key: "next", header: "Next", nowrap: true, render: (_, proposal) => <Next item={proposal} /> },
  issuesColumn,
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
  issuesColumn,
  updatedColumn,
];
