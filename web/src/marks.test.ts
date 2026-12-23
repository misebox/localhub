import { expect, test } from "bun:test";
import { markOf } from "./marks.ts";

test("an item has at most one mark", () => {
  expect(markOf({ kind: "issue", blockedReason: null, blockedBy: [] })).toBeNull();
  expect(markOf({ kind: "issue", blockedReason: "A key", blockedBy: [] })).toBe("blocked");
  expect(markOf({ kind: "issue", blockedReason: null, blockedBy: [3] })).toBe("blocked");
  const proposal = {
    kind: "proposal",
    isDraft: false,
    isMerged: false,
    publishedUrl: null,
  } as const;
  expect(markOf({ ...proposal, isDraft: true })).toBe("draft");
  expect(markOf({ ...proposal, isMerged: true })).toBe("merged");
  expect(markOf({ ...proposal, publishedUrl: "https://github.com/o/r/pull/1" })).toBe("published");
  expect(markOf(proposal)).toBeNull();
});
