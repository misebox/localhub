import type { ItemMark } from "./api/types.ts";

type Marked =
  | { kind: "issue"; blockedReason: string | null; blockedBy: readonly number[] }
  | { kind: "proposal"; isDraft: boolean; isMerged: boolean; publishedUrl: string | null };

/** The mark of an issue or a proposal, as a link to it has it. */
export function markOf(item: Marked): ItemMark | null {
  if (item.kind === "issue") {
    return item.blockedReason !== null || item.blockedBy.length > 0 ? "blocked" : null;
  }
  if (item.isDraft) return "draft";
  if (item.isMerged) return "merged";
  return item.publishedUrl === null ? null : "published";
}
