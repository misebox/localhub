import { For, Show } from "solid-js";
import type { IssueSummary, ProposalSummary } from "../api/types.ts";
import { Age } from "../components/Age.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { LabelChips } from "../components/LabelChip.tsx";
import { ItemStateLabel, StateLabel } from "../components/StateLabel.tsx";
import { markOf } from "../marks.ts";
import type { Column } from "../ui";
import type { IssueRow, TreePlace } from "./issueTree.ts";
import { nextStep } from "./nextStep.ts";
import { itemHref } from "../paths.ts";
import { to } from "../project.ts";

type Summary = IssueSummary | ProposalSummary;

const idColumn: Column<Summary> = {
  key: "id",
  header: "#",
  nowrap: true,
  render: (_, item) => <span class="id">#{item.id}</span>,
};

const createdColumn = ageColumn("createdAt", "Created");
const updatedColumn = ageColumn("updatedAt", "Last updated");

function ageColumn(key: "createdAt" | "updatedAt", header: string): Column<Summary> {
  return {
    key,
    header,
    align: "end",
    nowrap: true,
    // Above the row's link, as the age has text on hover; so it is a link too.
    render: (_, item) => (
      <a class={key === "createdAt" ? "created" : ""} href={itemHref(item.id)} tabindex={-1}>
        <Age at={item[key]} />
      </a>
    ),
  };
}

const unresolvedColumn: Column<Summary> = {
  key: "unresolvedCount",
  header: "Unresolved",
  align: "end",
  render: (_, item) => (
    <Show when={item.unresolvedCount > 0}>
      <span class="count">{item.unresolvedCount}</span>
    </Show>
  ),
};

function TitleLink(props: { item: Summary }) {
  return (
    <a class="row-link" href={itemHref(props.item.id)}>
      {props.item.title}
    </a>
  );
}

function ItemLinks(props: { ids: readonly number[] }) {
  return (
    <span class="item-links">
      <For each={props.ids}>{(id) => <a href={itemHref(id)}>#{id}</a>}</For>
    </span>
  );
}

function Next(props: { item: ProposalSummary }) {
  const step = () => nextStep(props.item);
  return (
    <Show when={step().href} fallback={<span class="muted">{step().label}</span>}>
      {(href) => (
        <a class="next-step" href={to(href())}>
          {step().label}
        </a>
      )}
    </Show>
  );
}

/** The lines from the row's parent in the tree, and those that go past the row. */
function TreeLines(props: { place: TreePlace }) {
  return (
    <span class="tree-lines" aria-hidden="true">
      <For each={props.place.lines}>{(goesOn) => <i class={{ "is-line": goesOn }} />}</For>
      <Show when={props.place.isLast !== null}>
        <i class={["is-line is-branch", { "is-last": props.place.isLast === true }]} />
      </Show>
    </span>
  );
}

export const ISSUE_COLUMNS: readonly Column<IssueRow>[] = [
  idColumn,
  {
    key: "title",
    header: "Title",
    render: (_, issue) => (
      <div class="issue-title">
        <Show when={issue.place}>{(place) => <TreeLines place={place()} />}</Show>
        <div>
          <TitleLink item={issue} />
          <Show when={issue.waitsFor.length > 0}>
            <span class="muted">
              {" "}
              waits for <ItemLinks ids={issue.waitsFor} />
            </span>
          </Show>
          <Show when={issue.place?.isRepeated}>
            {" "}
            <span class="tag">shown above</span>
          </Show>
        </div>
      </div>
    ),
  },
  {
    key: "state",
    header: "State",
    render: (_, issue) => <ItemStateLabel state={issue.state} mark={markOf(issue)} />,
  },
  {
    key: "issueType",
    header: "Type",
    render: (_, issue) => (
      <Show when={issue.issueType}>
        {(type) => <span class={`type-badge type-${type()}`}>{type()}</span>}
      </Show>
    ),
  },
  {
    key: "labels",
    header: "Labels",
    render: (_, issue) => <LabelChips labels={issue.labels} isLink />,
  },
  {
    key: "branches",
    header: "Branches",
    render: (_, issue) => (
      <span class="branches">
        <For each={issue.branches}>{(branch) => <BranchLink branch={branch} />}</For>
      </span>
    ),
  },
  {
    key: "commentCount",
    header: "Comments",
    align: "end",
    render: (_, issue) => (
      <Show when={issue.commentCount > 0}>
        <span class="comment-count">{issue.commentCount}</span>
      </Show>
    ),
  },
  unresolvedColumn,
  createdColumn,
  updatedColumn,
];

const issuesColumn: Column<ProposalSummary> = {
  key: "issues",
  header: "Issues",
  render: (_, proposal) => <ItemLinks ids={proposal.issues} />,
};

/** Those of the overview, which only has open proposals. */
export const ACTIVE_PROPOSAL_COLUMNS: readonly Column<ProposalSummary>[] = [
  idColumn,
  {
    key: "title",
    header: "Title",
    render: (_, proposal) => (
      <>
        <TitleLink item={proposal} />
        <Show when={proposal.isDraft}>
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
    render: (_, proposal) => <ItemStateLabel state={proposal.state} mark={markOf(proposal)} />,
  },
  {
    key: "verdict",
    header: "Verdict",
    render: (_, proposal) => (
      <Show when={proposal.verdict}>{(verdict) => <StateLabel state={verdict()} />}</Show>
    ),
  },
  unresolvedColumn,
  issuesColumn,
  updatedColumn,
];
