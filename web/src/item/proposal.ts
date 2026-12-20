import type { Proposal } from "../api/types.ts";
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

const describeUnresolved = (proposal: Proposal) =>
  `${formatCount(countUnresolved(proposal), "comment")} to resolve first`;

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
