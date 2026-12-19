import type { ItemMark } from "./api/types.ts";

type Marked =
  | { kind: "issue"; blockedReason: string | null }
  | { kind: "proposal"; isDraft: boolean; isMerged: boolean };

/** The mark of an issue or a proposal, as a link to it has it. */
export function markOf(item: Marked): ItemMark | null {
  if (item.kind === "issue") return item.blockedReason === null ? null : "blocked";
  if (item.isDraft) return "draft";
  return item.isMerged ? "merged" : null;
}
