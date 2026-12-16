import type { Comment, ItemEvent } from "../api/types.ts";

export interface AgentRequest {
  asked: ItemEvent;
  /** When an agent saw it, or null while it waits. */
  seen: ItemEvent | null;
}

interface Activity {
  events: readonly ItemEvent[];
  comments: readonly Pick<Comment, "author" | "createdAt">[];
}

/** The last request to an agent, until it is cancelled or the agent comments on it. */
export function findAgentRequest({ events, comments }: Activity): AgentRequest | null {
  const index = events.findLastIndex((event) => event.kind === "asked");
  const asked = events[index];
  const answer = events
    .slice(index + 1)
    .find((event) => event.kind === "seen" || event.kind === "ask_cancelled");
  if (!asked || answer?.kind === "ask_cancelled") return null;
  if (!answer) return { asked, seen: null };
  const isAnswered = comments.some(
    ({ author, createdAt }) =>
      author.kind === "agent" && Date.parse(createdAt) >= Date.parse(answer.createdAt),
  );
  return isAnswered ? null : { asked, seen: answer };
}
