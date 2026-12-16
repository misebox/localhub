import { expect, test } from "bun:test";
import { at, testComment as comment, testCommit, testEvent as event } from "./testData.ts";
import { buildTimeline, listThreads, nextUnresolved, stepThread } from "./timeline.ts";

test("the timeline mixes threads and events by time, with replies in their thread", () => {
  const comments = [comment(1), comment(2, { parent: 1 }), comment(4)];
  const events = [event(1, { createdAt: at(3) }), event(2, { kind: "resolved", comment: 1 })];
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

test("entries stand under the commit they were made on, not under a later one", () => {
  const comments = [comment(2, { commit: "a" }), comment(6, { commit: "a" })];
  const events = [
    event(1, { kind: "readied", createdAt: at(1) }),
    event(2, { kind: "resolved", comment: 2, commit: "b", createdAt: at(7) }),
    event(3, { kind: "approved", commit: "b", createdAt: at(8) }),
  ];
  const commits = [testCommit("b", 5), testCommit("a", 0)];
  const keys = buildTimeline({ comments, events, commits }).map((entry) => entry.key);
  expect(keys).toEqual([
    "commit-a",
    "event-1",
    "comment-2",
    "comment-6",
    "commit-b",
    "event-2",
    "event-3",
  ]);
});

test("entries before the first commit come first", () => {
  const timeline = buildTimeline({
    comments: [comment(1)],
    events: [],
    commits: [testCommit("a", 5)],
  });
  expect(timeline.map((entry) => entry.key)).toEqual(["comment-1", "commit-a"]);
});
