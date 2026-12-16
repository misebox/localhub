import { expect, test } from "bun:test";
import { findAgentRequest } from "./agentRequest.ts";
import { at, testComment, testEvent } from "./testData.ts";

const agent = { kind: "agent", name: "claude-code" } as const;
const asked = testEvent(1, { kind: "asked", createdAt: at(1) });
const seen = testEvent(2, { kind: "seen", author: agent, createdAt: at(3) });

test("a request waits until an agent sees it", () => {
  expect(findAgentRequest({ events: [], comments: [] })).toBeNull();
  expect(findAgentRequest({ events: [asked], comments: [] })).toEqual({ asked, seen: null });
  expect(findAgentRequest({ events: [asked, seen], comments: [] })).toEqual({ asked, seen });
});

test("a request ends when it is cancelled or the agent comments after seeing it", () => {
  const cancelled = testEvent(2, { kind: "ask_cancelled" });
  expect(findAgentRequest({ events: [asked, cancelled], comments: [] })).toBeNull();
  const events = [asked, seen];
  const before = testComment(2, { author: agent });
  expect(findAgentRequest({ events, comments: [before, testComment(4)] })?.seen).toEqual(seen);
  expect(findAgentRequest({ events, comments: [testComment(4, { author: agent })] })).toBeNull();
});

test("a new request after the last one waits again", () => {
  const again = testEvent(3, { kind: "asked", createdAt: at(5) });
  const request = findAgentRequest({ events: [asked, seen, again], comments: [] });
  expect(request).toEqual({ asked: again, seen: null });
});
