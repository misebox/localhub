import type { ProposalSummary } from "../api/types.ts";
import { formatCount } from "../format.ts";

export interface NextStep {
  label: string;
  /** Where to do it; null while it is someone else's turn. */
  href: string | null;
}

/** What an active proposal needs before anything else. */
export function nextStep(proposal: ProposalSummary): NextStep {
  const { id, state, verdict, mergeability, unresolvedCount } = proposal;
  if (state === "open" && verdict === "changes_requested") {
    return { label: "Waiting for changes", href: null };
  }
  if (state === "open" && mergeability === "conflicting") {
    return { label: "Resolve conflicts", href: `/${id}/conflicts` };
  }
  if (unresolvedCount > 0) {
    return {
      label: `Resolve ${formatCount(unresolvedCount, "comment")}`,
      href: `/${id}#unresolved`,
    };
  }
  if (state === "draft") return { label: "Finish the draft", href: `/${id}` };
  return verdict === "approved"
    ? { label: "Merge", href: `/${id}` }
    : { label: "Review", href: `/${id}/files` };
}
