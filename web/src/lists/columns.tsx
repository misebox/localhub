import { For, Show } from "solid-js";
import type { IssueSummary, ProposalSummary } from "../api/types.ts";
import { Age } from "../components/Age.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { LabelChips } from "../components/LabelChip.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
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
const updatedColumn = ageColumn("updatedAt", "Updated");

function ageColumn(key: "createdAt" | "updatedAt", header: string): Column<Summary> {
  return {
    key,
    header,
    align: "end",
    nowrap: true,
    // Above the row's link, as the age has text on hover; so it is a link too.
    render: (_, item) => (
      <a
        class={key === "createdAt" ? "created" : ""}
        href={itemHref(item.kind, item.id)}
        tabindex={-1}
      >
        <Age at={item[key]} />
      </a>
    ),
  };
}

function UnresolvedCount(props: { count: number }) {
  return (
    <Show when={props.count > 0}>
      <span class="count" title={`${props.count} unresolved`}>
        {props.count}
      </span>
    </Show>
  );
}

const unresolvedColumn: Column<Summary> = {
  key: "unresolvedCount",
  header: "Unresolved",
  align: "end",
  render: (_, item) => <UnresolvedCount count={item.unresolvedCount} />,
};

/** The comments of an issue, and beside them how many are unresolved. */
const commentsColumn: Column<IssueSummary> = {
  key: "commentCount",
  header: "Comments",
  align: "end",
  nowrap: true,
  render: (_, issue) => (
    <span class="comments">
      <Show when={issue.commentCount > 0}>
        <span class="comment-count" title={`${issue.commentCount} comments`}>
          <svg viewBox="0 0 16 16" width="13" height="13" aria-hidden="true">
            <path d="M2.5 3h11v7.5h-6l-3 2.5v-2.5h-2z" />
          </svg>
          {issue.commentCount}
        </span>
      </Show>
      <UnresolvedCount count={issue.unresolvedCount} />
    </span>
  ),
};

/** One label: the mark, such as blocked or merged, which tells the state too, else the state. */
function stateColumn<T extends Summary>(): Column<T> {
  return {
    key: "state",
    header: "State",
    nowrap: true,
    render: (_, item) => <StateLabel state={markOf(item) ?? item.state} />,
  };
}

function TitleLink(props: { item: Summary }) {
  return (
    <a class="row-link" href={itemHref(props.item.kind, props.item.id)}>
      {props.item.title}
    </a>
  );
}

function IssueLinks(props: { ids: readonly number[] }) {
  return (
    <span class="item-links">
      <For each={props.ids}>{(id) => <a href={itemHref("issue", id)}>#{id}</a>}</For>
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
              waits for <IssueLinks ids={issue.waitsFor} />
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
  stateColumn(),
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
  commentsColumn,
  createdColumn,
  updatedColumn,
];

const issuesColumn: Column<ProposalSummary> = {
  key: "issues",
  header: "Issues",
  render: (_, proposal) => <IssueLinks ids={proposal.issues} />,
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
        <Show when={proposal.publishedUrl !== null}>
          {" "}
          <StateLabel state="published" />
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
  stateColumn(),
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
