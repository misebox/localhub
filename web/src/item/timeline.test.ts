import { expect, test } from "bun:test";
import type { Comment, ItemEvent } from "../api/types.ts";
import { buildTimeline, listThreads, nextUnresolved, stepThread } from "./timeline.ts";

const author = { kind: "human", name: "user" } as const;

const comment = (number: number, rest: Partial<Comment> = {}): Comment => ({
  number,
  parent: null,
  category: null,
  body: "text",
  bodyHtml: "<p>text</p>",
  isResolved: false,
  author,
  revision: 0,
  isDeleted: false,
  createdAt: `2026-01-31T09:0${number}:00Z`,
  ...rest,
});

const event = (id: number, rest: Partial<ItemEvent>): ItemEvent => ({
  id,
  kind: "closed",
  comment: null,
  detail: null,
  author,
  createdAt: "2026-01-31T09:00:00Z",
  ...rest,
});

test("the timeline mixes threads and events by time, with replies in their thread", () => {
  const comments = [comment(1), comment(2, { parent: 1 }), comment(4)];
  const events = [
    event(1, { createdAt: "2026-01-31T09:03:00Z" }),
    event(2, { kind: "resolved", comment: 1 }),
  ];
  const keys = buildTimeline({ comments, events }).map((entry) => entry.key);
  expect(keys).toEqual(["comment-1", "event-1", "comment-4"]);
});

test("a thread knows its last resolution only while it is resolved", () => {
  const events = [1, 2].map((id) => event(id, { kind: "resolved", comment: 1 }));
  const resolved = listThreads({ comments: [comment(1, { isResolved: true })], events });
  expect(resolved[0]?.resolution?.id).toBe(2);
  expect(listThreads({ comments: [comment(1)], events })[0]?.resolution).toBeNull();
});

test("stepping goes round at both ends and starts at the first or the last", () => {
  const comments = [comment(1), comment(2, { parent: 1 }), comment(3), comment(4)];
  const threads = listThreads({ comments, events: [] });
  expect(stepThread(threads, null, 1)).toBe(1);
  expect(stepThread(threads, null, -1)).toBe(4);
  expect(stepThread(threads, 2, 1)).toBe(3);
  expect(stepThread(threads, 4, 1)).toBe(1);
  expect(stepThread(threads, 1, -1)).toBe(4);
  expect(stepThread([], null, 1)).toBeNull();
});

test("the next unresolved thread skips resolved and deleted ones and itself", () => {
  const comments = [
    comment(1),
    comment(2),
    comment(3, { isResolved: true }),
    comment(4, { isDeleted: true }),
  ];
  const threads = listThreads({ comments, events: [] });
  expect(nextUnresolved(threads, 2)).toBe(1);
  expect(nextUnresolved(threads.slice(1), 2)).toBeNull();
});
