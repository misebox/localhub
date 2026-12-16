import type { Comment, Item, ItemEvent } from "../api/types.ts";

export interface Thread {
  root: Comment;
  replies: Comment[];
  /** The last time it was resolved, while it is. */
  resolution: ItemEvent | null;
}

export type TimelineEntry =
  | { key: string; at: string; thread: Thread }
  | { key: string; at: string; event: ItemEvent };

type Conversation = Pick<Item, "comments" | "events">;

export function listThreads({ comments, events }: Conversation): Thread[] {
  return comments
    .filter((comment) => comment.parent === null)
    .map((root) => ({
      root,
      replies: comments.filter((comment) => comment.parent === root.number),
      resolution: root.isResolved
        ? (events.findLast((e) => e.kind === "resolved" && e.comment === root.number) ?? null)
        : null,
    }));
}

/** Threads and the events of the item itself, oldest first. */
export function buildTimeline(item: Conversation): TimelineEntry[] {
  const threads = listThreads(item).map((thread) => ({
    key: `comment-${thread.root.number}`,
    at: thread.root.createdAt,
    thread,
  }));
  const events = item.events
    .filter((event) => event.comment === null)
    .map((event) => ({ key: `event-${event.id}`, at: event.createdAt, event }));
  return [...threads, ...events].toSorted((a, b) => Date.parse(a.at) - Date.parse(b.at));
}

export function isUnresolved({ root }: Thread): boolean {
  return !root.isResolved && !root.isDeleted;
}

/** The thread that has the comment, as an index; -1 if there is none. */
export function findThread(threads: readonly Thread[], comment: number | null): number {
  return threads.findIndex(
    ({ root, replies }) =>
      root.number === comment || replies.some((reply) => reply.number === comment),
  );
}

/** The first comment of the thread `by` steps away, going round at the ends. */
export function stepThread(
  threads: readonly Thread[],
  current: number | null,
  by: 1 | -1,
): number | null {
  const index = findThread(threads, current);
  const start = index === -1 && by === -1 ? 0 : index;
  return threads.at((start + by) % threads.length)?.root.number ?? null;
}

/** The next unresolved thread after `current`, going round at the end. */
export function nextUnresolved(threads: readonly Thread[], current: number): number | null {
  const index = findThread(threads, current);
  const others = [...threads.slice(index + 1), ...threads.slice(0, Math.max(index, 0))];
  return others.find(isUnresolved)?.root.number ?? null;
}
