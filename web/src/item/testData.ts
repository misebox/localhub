import type { Comment, Commit, ItemEvent } from "../api/types.ts";

const author = { kind: "human", name: "user" } as const;

/** Comment `n` is written at 09:0n. */
export function testComment(number: number, rest: Partial<Comment> = {}): Comment {
  return {
    number,
    parent: null,
    category: null,
    body: "text",
    bodyHtml: "<p>text</p>",
    commit: null,
    position: null,
    reactions: [],
    isResolved: false,
    author,
    revision: 0,
    isDeleted: false,
    createdAt: at(number),
    ...rest,
  };
}

export function testEvent(id: number, rest: Partial<ItemEvent> = {}): ItemEvent {
  return {
    id,
    kind: "closed",
    comment: null,
    commit: null,
    detail: null,
    author,
    createdAt: at(0),
    ...rest,
  };
}

export function testCommit(hash: string, minute: number): Commit {
  return { hash, subject: hash, committedAt: at(minute), isReplaced: false, isMerge: false };
}

export function at(minute: number): string {
  return `2026-01-31T09:0${minute}:00Z`;
}
