import type { Comment, Commit, Item, ItemEvent } from "../api/types.ts";

export interface Thread {
  root: Comment;
  replies: Comment[];
  /** The last time it was resolved, while it is. */
  resolution: ItemEvent | null;
}

interface EntryBase {
  key: string;
  at: string;
}
type Note = EntryBase & { madeOn: string | null } & ({ thread: Thread } | { event: ItemEvent });
export type TimelineEntry = (EntryBase & { commit: Commit }) | Note;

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

/**
 * Commits, threads and events, oldest first. What was made on a commit stands
 * under it, even if a newer commit is older than the note.
 */
export function buildTimeline(item: Conversation & { commits?: Commit[] }): TimelineEntry[] {
  const threads = listThreads(item).map((thread) => ({
    key: `comment-${thread.root.number}`,
    at: thread.root.createdAt,
    madeOn: thread.root.commit,
    thread,
  }));
  const events = item.events.filter(isShown).map((event) => ({
    key: `event-${event.id}`,
    at: event.createdAt,
    madeOn: event.commit,
    event,
  }));
  const commits = (item.commits ?? [])
    .map((commit) => ({ key: `commit-${commit.hash}`, at: commit.committedAt, commit }))
    .toSorted(byTime);

  const notes: Note[] = [...threads, ...events].toSorted(byTime);
  const groupOf = (note: Note): number => {
    const own = commits.findIndex(({ commit }) => commit.hash === note.madeOn);
    return own === -1 ? commits.findLastIndex((commit) => byTime(commit, note) <= 0) : own;
  };
  return [
    ...notes.filter((note) => groupOf(note) === -1),
    ...commits.flatMap((commit, i) => [commit, ...notes.filter((note) => groupOf(note) === i)]),
  ];
}

/** Events of a comment show on its thread; on a proposal, also when it was resolved. */
function isShown(event: ItemEvent): boolean {
  if (event.comment === null) return true;
  return event.commit !== null && (event.kind === "resolved" || event.kind === "unresolved");
}

function byTime(a: EntryBase, b: EntryBase): number {
  return Date.parse(a.at) - Date.parse(b.at);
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
