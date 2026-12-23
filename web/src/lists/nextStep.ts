import type { ProposalSummary } from "../api/types.ts";
import { formatCount } from "../format.ts";
import { itemPath } from "../paths.ts";

export interface NextStep {
  label: string;
  /** Where to do it; null while it is someone else's turn. */
  href: string | null;
}

/** What an open proposal needs before anything else. */
export function nextStep(proposal: ProposalSummary): NextStep {
  const { id, isDraft, verdict, mergeability, unresolvedCount } = proposal;
  const page = (rest = "") => itemPath("proposal", id, rest);
  if (!isDraft && verdict === "changes_requested") {
    return { label: "Waiting for changes", href: null };
  }
  if (!isDraft && mergeability === "conflicting") {
    return { label: "Resolve conflicts", href: page("/conflicts") };
  }
  if (unresolvedCount > 0) {
    return {
      label: `Resolve ${formatCount(unresolvedCount, "comment")}`,
      href: page("#unresolved"),
    };
  }
  if (isDraft) return { label: "Finish the draft", href: page() };
  if (proposal.publishedUrl !== null) return { label: "Merge on GitHub", href: null };
  return verdict === "approved"
    ? { label: "Merge", href: page() }
    : { label: "Review", href: page("/files") };
}
