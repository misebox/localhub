import type { Author, Reaction, ReactionKind } from "../api/types.ts";

/** In the order they are shown. */
export const REACTIONS: readonly { kind: ReactionKind; emoji: string; label: string }[] = [
  { kind: "ok", emoji: "👍", label: "Sounds good" },
  { kind: "not_sure", emoji: "🤔", label: "Not sure" },
  { kind: "explain", emoji: "❓", label: "Please explain" },
  { kind: "what", emoji: "❗", label: "What?!" },
  { kind: "done", emoji: "✅", label: "Done" },
];

export function hasReacted(
  reactions: readonly Reaction[],
  kind: ReactionKind,
  isOwn: (author: Author) => boolean,
): boolean {
  return reactions.some((reaction) => reaction.kind === kind && reaction.authors.some(isOwn));
}
