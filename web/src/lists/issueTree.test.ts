import { expect, test } from "bun:test";
import type { IssueSummary } from "../api/types.ts";
import { toIssueTree } from "./issueTree.ts";

function issue(id: number, dependsOn: number[] = []): IssueSummary {
  return {
    id,
    kind: "issue",
    title: `Issue ${id}`,
    state: "open",
    blockedReason: null,
    blockedBy: [],
    issueType: null,
    labels: [],
    branches: [],
    dependsOn,
    waitsFor: dependsOn,
    commentCount: 0,
    unresolvedCount: 0,
    createdAt: "2026-01-31T09:00:00Z",
    updatedAt: "2026-01-31T09:00:00Z",
  };
}

/** Draws the rows as text, with "*" after a repeated one. */
function draw(issues: IssueSummary[]): string[] {
  return toIssueTree(issues).map(({ id, place }) => {
    const lines = place?.lines.map((goesOn) => (goesOn ? "| " : "  ")).join("") ?? "";
    const elbow = place?.isLast === null ? "" : place?.isLast ? "L " : "+ ";
    return `${lines}${elbow}${id}${place?.isRepeated ? "*" : ""}`;
  });
}

test("issues are under the ones that depend on them, in the order of the list", () => {
  const issues = [issue(5), issue(4, [2]), issue(3, [1]), issue(2, [1]), issue(1)];
  expect(draw(issues)).toEqual(["5", "4", "L 2", "  L 1", "3", "L 1*"]);
});

test("an issue that two depend on is under both, and what it depends on only once", () => {
  const issues = [issue(1), issue(2, [1]), issue(3, [1]), issue(4, [2, 3]), issue(5, [4])];
  expect(draw(issues)).toEqual(["5", "L 4", "  + 2", "  | L 1", "  L 3", "    L 1*"]);
});

test("an issue that only hidden issues depend on is a root", () => {
  expect(draw([issue(1)])).toEqual(["1"]);
});
