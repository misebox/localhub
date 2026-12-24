import type { Branch, Job, Proposal } from "../api/types.ts";
import type { Staleness } from "../commands/JobSummary.tsx";
import { formatCount } from "../format.ts";
import { isUnresolved, listThreads } from "./timeline.ts";

/** What stops an approval, as sentences; empty if nothing does. */
export function listApproveProblems(proposal: Proposal): string[] {
  return proposal.approveBlockers.map((code) =>
    code === "unresolved_comments" ? describeUnresolved(proposal) : code.replaceAll("_", " "),
  );
}

/** What stops a merge, as sentences; empty if nothing does. */
export function listMergeProblems(proposal: Proposal): string[] {
  const problems = proposal.mergeBlockers.map(({ code, message }) => {
    if (code === "not_approved") return "Not approved";
    if (code === "unresolved_comments") return describeUnresolved(proposal);
    return message.replace(`#${proposal.id}: `, "");
  });
  if (proposal.mergeability.status === "conflicting") {
    problems.push(`Conflicts with ${proposal.baseBranch}`);
  }
  if (proposal.mergeability.status === "unknown") problems.push("The branch was not found");
  return problems;
}

/** What stops publishing an open proposal, even as a draft; empty if nothing does. */
export function listPublishProblems(
  proposal: Pick<Proposal, "headCommit" | "publishedUrl">,
): string[] {
  if (proposal.publishedUrl !== null) return ["Published already"];
  return proposal.headCommit === null ? ["The branch was not found"] : [];
}

/** Why only a draft pull request can be made; null if any can. */
export function draftOnlyReason(proposal: Pick<Proposal, "isDraft" | "verdict">): string | null {
  if (proposal.isDraft) return "The proposal is a draft";
  return proposal.verdict === "approved" ? null : "Not approved";
}

/** The base branch on GitHub to start with: the proposal's, if the remote has it. */
export function defaultRemoteBase(
  proposal: Pick<Proposal, "baseBranch">,
  branches: readonly string[],
): string {
  return branches.includes(proposal.baseBranch) ? proposal.baseBranch : "";
}

/** The branches a proposal can merge into: all but its own, its base first if it is gone. */
export function listBaseChoices(
  proposal: Pick<Proposal, "branch" | "baseBranch">,
  branches: readonly string[],
): string[] {
  const choices = branches.filter((name) => name !== proposal.branch);
  return choices.includes(proposal.baseBranch) ? choices : [proposal.baseBranch, ...choices];
}

/** The branches a proposal can take: those but its base without another open proposal,
 * its own first if it is gone. */
export function listBranchChoices(
  proposal: Pick<Proposal, "id" | "branch" | "baseBranch">,
  branches: readonly Pick<Branch, "name" | "proposal">[],
): string[] {
  const choices = branches
    .filter((b) => b.name !== proposal.baseBranch && (b.proposal ?? proposal.id) === proposal.id)
    .map((b) => b.name);
  const own = proposal.branch;
  return own === null || choices.includes(own) ? choices : [own, ...choices];
}

const describeUnresolved = (proposal: Proposal) =>
  `${formatCount(countUnresolved(proposal), "comment")} to resolve first`;

/** Whether a job runs on the newest commit of its proposal, so a new commit makes it old. */
export const isOnHead = (job: Job) => job.event === "proposal" || job.event === "approved";

/** Why the success of a job on the newest commit says less: the base branch moved on. */
export function stalenessOf(proposal: Proposal, job: Job): Staleness | null {
  const isCurrent = isOnHead(job) && job.commit === proposal.headCommit;
  if (!proposal.isBehindBase || !isCurrent || job.state !== "succeeded") return null;
  return proposal.mergeability.status === "conflicting"
    ? { isOutdated: true, reason: `conflicts with ${proposal.baseBranch}` }
    : { isOutdated: false, reason: `${proposal.baseBranch} has moved since` };
}

/**
 * Whether squashing changes anything: the branch has two or more commits of its own,
 * not counting merges of the base branch.
 */
export function canSquash(proposal: Pick<Proposal, "commits">): boolean {
  return proposal.commits.filter((commit) => !commit.isReplaced && !commit.isMerge).length >= 2;
}

export function countUnresolved(proposal: Pick<Proposal, "comments" | "events">): number {
  return listThreads(proposal).filter(isUnresolved).length;
}
