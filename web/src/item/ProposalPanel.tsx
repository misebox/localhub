import { createSignal, For, onSettled, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { Proposal, Verdict } from "../api/types.ts";
import { CommitLink } from "../components/CommitLink.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { formatCount } from "../format.ts";
import { itemHref } from "../paths.ts";
import { Alert, Button } from "../ui";
import { BranchPicker } from "./BranchPicker.tsx";
import { FIRST_UNRESOLVED } from "./createCommentTarget.ts";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { MergeDialog } from "./MergeDialog.tsx";
import {
  countUnresolved,
  listApproveProblems,
  listMergeProblems,
  listPublishProblems,
} from "./proposal.ts";
import { PublishDialog } from "./PublishDialog.tsx";
import { UpdateBranch } from "./UpdateBranch.tsx";

interface ProposalPanelProps {
  proposal: Proposal;
  /** Only what the buttons need, in one line. */
  isCompact?: boolean;
}

/** How far the proposal is from a merge, and the buttons to get there. */
export function ProposalPanel(props: ProposalPanelProps) {
  const [keptBranchReason, setKeptBranchReason] = createSignal<string | null>(null);
  return (
    <Show when={!props.proposal.isDeleted}>
      <Show when={props.proposal.state === "open" && props.proposal.isDraft}>
        <DraftPanel proposal={props.proposal} />
      </Show>
      <Show when={props.proposal.state === "open" && !props.proposal.isDraft}>
        <OpenPanel
          proposal={props.proposal}
          isCompact={props.isCompact ?? false}
          onMerged={setKeptBranchReason}
        />
      </Show>
      <Show when={props.proposal.mergeCommit}>
        {(hash) => (
          <p>
            Merged into {props.proposal.baseBranch} as <CommitLink hash={hash()} />
          </p>
        )}
      </Show>
      <Show when={keptBranchReason()}>
        {(reason) => <Alert variant="warning">The branch was kept: {reason()}</Alert>}
      </Show>
    </Show>
  );
}

function DraftPanel(props: { proposal: Proposal }) {
  const { send } = useItem();
  const change = createTask();
  return (
    <section class="panel">
      <p>
        {props.proposal.branch === null
          ? "A draft without a branch. It needs one before it is ready for review."
          : "A draft cannot be approved or merged."}
      </p>
      <Show when={props.proposal.headCommit === null}>
        <BranchPicker proposal={props.proposal} />
      </Show>
      <UpdateBranch proposal={props.proposal} />
      <ErrorText message={change.error()} />
      <Show when={props.proposal.branch !== null}>
        <div class="panel-buttons">
          <Button
            variant="primary"
            loading={change.isBusy()}
            onClick={() => void change.run(() => send("PUT", "/draft", { isDraft: false }))}
          >
            Ready for review
          </Button>
          <Show
            when={props.proposal.publishedUrl}
            fallback={<PublishButton proposal={props.proposal} size="md" />}
          >
            {(url) => <OpenPullRequest url={url()} />}
          </Show>
        </div>
      </Show>
    </section>
  );
}

interface OpenPanelProps {
  proposal: Proposal;
  isCompact: boolean;
  onMerged: (keptBranchReason: string | null) => void;
}

function OpenPanel(props: OpenPanelProps) {
  const session = useItem();
  const judgement = createTask();
  const [isMerging, setIsMerging] = createSignal(false);
  const approveProblems = () => listApproveProblems(props.proposal);
  const mergeProblems = () => listMergeProblems(props.proposal);
  const publishProblems = () => listPublishProblems(props.proposal);
  const unresolved = () => countUnresolved(props.proposal);
  const buttonSize = () => (props.isCompact ? "sm" : "md");
  /** False while the branch is not found: there is no commit to judge. */
  const hasCommits = () => props.proposal.headCommit !== null;

  // A change in a worktree does not change the revision that the pages poll.
  const reloadIfDirty = () => {
    const isDirty = props.proposal.mergeBlockers.some((b) => b.code === "uncommitted_changes");
    if (isDirty) session.reload();
  };
  onSettled(() => {
    window.addEventListener("focus", reloadIfDirty);
    return () => window.removeEventListener("focus", reloadIfDirty);
  });

  /** Null takes back the verdict. */
  const judge = (verdict: Verdict | null) =>
    void judgement.run(async () => {
      const { id, headCommit: commit } = props.proposal;
      await sendJson("POST", `/api/proposals/${id}/verdicts`, { verdict, commit });
      session.reload();
    });

  return (
    <section class="panel">
      <Show when={!props.isCompact} fallback={<CompactChecks proposal={props.proposal} />}>
        <ul class="checks">
          <li>
            <Show when={props.proposal.verdict} fallback="No verdict for the newest commit">
              {(verdict) => <StateLabel state={verdict()} />}
            </Show>
          </li>
          <li>
            <MergeabilityText proposal={props.proposal} />
          </li>
          <Show when={unresolved() > 0}>
            <li>
              <a href={itemHref("proposal", props.proposal.id, FIRST_UNRESOLVED)}>
                {formatCount(unresolved(), "unresolved comment")}
              </a>
            </li>
          </Show>
        </ul>
        <Show when={props.proposal.mergeability.status === "conflicting"}>
          <p>
            <a href={itemHref("proposal", props.proposal.id, "/conflicts")}>Resolve conflicts</a>
          </p>
        </Show>
        <Show when={props.proposal.headCommit === null}>
          <BranchPicker proposal={props.proposal} />
        </Show>
        <UpdateBranch proposal={props.proposal} />
      </Show>
      <ErrorText message={judgement.error()} />
      <div class="panel-buttons">
        <Button
          size={buttonSize()}
          disabled={
            !hasCommits() || approveProblems().length > 0 || props.proposal.verdict === "approved"
          }
          loading={judgement.isBusy()}
          onClick={() => judge("approved")}
        >
          Approve
        </Button>
        <Button
          size={buttonSize()}
          disabled={!hasCommits() || props.proposal.verdict === "changes_requested"}
          loading={judgement.isBusy()}
          onClick={() => judge("changes_requested")}
        >
          Request changes
        </Button>
        <Show when={props.proposal.verdict !== null}>
          <Button size={buttonSize()} loading={judgement.isBusy()} onClick={() => judge(null)}>
            Withdraw verdict
          </Button>
        </Show>
        <Show
          when={props.proposal.publishedUrl}
          fallback={
            <>
              <Button
                variant="primary"
                size={buttonSize()}
                disabled={mergeProblems().length > 0}
                onClick={() => setIsMerging(true)}
              >
                Merge
              </Button>
              <PublishButton proposal={props.proposal} size={buttonSize()} />
            </>
          }
        >
          {(url) => <OpenPullRequest url={url()} />}
        </Show>
      </div>
      <Show when={!props.isCompact}>
        <Problems title="Cannot approve yet:" problems={approveProblems()} />
      </Show>
      <Show when={props.proposal.publishedUrl === null}>
        <Problems title="Cannot merge yet:" problems={mergeProblems()} />
        <Show when={!props.isCompact}>
          <Problems title="Cannot publish yet:" problems={publishProblems()} />
        </Show>
      </Show>
      <MergeDialog
        open={isMerging()}
        proposal={props.proposal}
        onMerged={props.onMerged}
        onClose={() => setIsMerging(false)}
      />
    </section>
  );
}

/** A draft or unapproved proposal is published as a draft pull request; the dialog says so. */
function PublishButton(props: { proposal: Proposal; size: "sm" | "md" }) {
  const [isPublishing, setIsPublishing] = createSignal(false);
  return (
    <>
      <Button
        size={props.size}
        disabled={listPublishProblems(props.proposal).length > 0}
        onClick={() => setIsPublishing(true)}
      >
        Publish
      </Button>
      <PublishDialog
        open={isPublishing()}
        proposal={props.proposal}
        onClose={() => setIsPublishing(false)}
      />
    </>
  );
}

function OpenPullRequest(props: { url: string }) {
  return (
    <a href={props.url} target="_blank" rel="noreferrer">
      Open pull request
    </a>
  );
}

function CompactChecks(props: { proposal: Proposal }) {
  return <Show when={props.proposal.verdict}>{(verdict) => <StateLabel state={verdict()} />}</Show>;
}

function MergeabilityText(props: { proposal: Proposal }) {
  return (
    <Show
      when={props.proposal.mergeability.status === "conflicting"}
      fallback={
        props.proposal.mergeability.status === "mergeable"
          ? `No conflicts with ${props.proposal.baseBranch}`
          : "The branch was not found"
      }
    >
      <StateLabel state="conflicts" /> with {props.proposal.baseBranch} in{" "}
      <For each={props.proposal.mergeability.paths}>
        {(path, i) => (
          <>
            {i() > 0 ? ", " : ""}
            <code>{path}</code>
          </>
        )}
      </For>
    </Show>
  );
}

function Problems(props: { title: string; problems: readonly string[] }) {
  return (
    <Show when={props.problems.length > 0}>
      <p class="muted">
        {props.title} {props.problems.join(", ")}
      </p>
    </Show>
  );
}
