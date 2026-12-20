import { expect, test } from "bun:test";
import { markOf } from "./marks.ts";

test("an item has at most one mark", () => {
  expect(markOf({ kind: "issue", blockedReason: null, blockedBy: [] })).toBeNull();
  expect(markOf({ kind: "issue", blockedReason: "A key", blockedBy: [] })).toBe("blocked");
  expect(markOf({ kind: "issue", blockedReason: null, blockedBy: [3] })).toBe("blocked");
  expect(markOf({ kind: "proposal", isDraft: true, isMerged: false })).toBe("draft");
  expect(markOf({ kind: "proposal", isDraft: false, isMerged: true })).toBe("merged");
  expect(markOf({ kind: "proposal", isDraft: false, isMerged: false })).toBeNull();
});
