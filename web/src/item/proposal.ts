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
  const checkProblem = describeCheckProblem(proposal);
  if (checkProblem) problems.push(checkProblem);
  return problems;
}

/** Why Proposal Check stops a merge; null if it does not. */
function describeCheckProblem({ isCheckRequired, check, headCommit }: Proposal): string | null {
  if (!isCheckRequired) return null;
  if (check === null || check.commit !== headCommit) {
    return "Proposal Check has not run on the newest commit";
  }
  if (check.state === "succeeded") return null;
  return check.state === "waiting" || check.state === "running"
    ? "Proposal Check is running"
    : `Proposal Check ${check.state}`;
}

export function countUnresolved(proposal: Pick<Proposal, "comments" | "events">): number {
  return listThreads(proposal).filter(isUnresolved).length;
}

/** The state a closed proposal goes back to. */
export function stateBeforeClose(events: readonly ItemEvent[]): "draft" | "open" {
  return events.findLast((event) => event.kind === "closed")?.detail === "draft" ? "draft" : "open";
}
