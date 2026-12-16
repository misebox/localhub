import type { ItemEvent, Proposal } from "../api/types.ts";
import { formatCount } from "../format.ts";
import { isUnresolved, listThreads } from "./timeline.ts";

/** What stops an approval, as sentences; empty if nothing does. */
export function listApproveProblems(proposal: Proposal): string[] {
  return proposal.approveBlockers.map((code) =>
    code === "unresolved_comments"
      ? `${formatCount(countUnresolved(proposal), "comment")} to resolve first`
      : code.replaceAll("_", " "),
  );
}

/** What stops a merge, as sentences; empty if nothing does. */
export function listMergeProblems(proposal: Proposal): string[] {
  const problems = listApproveProblems(proposal);
  if (proposal.verdict !== "approved") problems.unshift("Not approved");
  if (proposal.mergeability.status === "conflicting") {
    problems.push(`Conflicts with ${proposal.baseBranch}`);
  }
  if (proposal.mergeability.status === "unknown") problems.push("The branch was not found");
  return problems;
}

export function countUnresolved(proposal: Pick<Proposal, "comments" | "events">): number {
  return listThreads(proposal).filter(isUnresolved).length;
}

/** The state a closed proposal goes back to. */
export function stateBeforeClose(events: readonly ItemEvent[]): "draft" | "open" {
  return events.findLast((event) => event.kind === "closed")?.detail === "draft" ? "draft" : "open";
}
