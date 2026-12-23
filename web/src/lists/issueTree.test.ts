import { expect, test } from "bun:test";
import type { IssueSummary } from "../api/types.ts";
import { toIssueTree } from "./issueTree.ts";

function issue(id: number, parentId: number | null = null, dependsOn: number[] = []): IssueSummary {
  return {
    id,
    kind: "issue",
    title: `Issue ${id}`,
    state: "open",
    blockedReason: null,
    blockedBy: [],
    issueType: null,
    parentId,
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

/** Draws the rows as text. */
function draw(issues: IssueSummary[]): string[] {
  return toIssueTree(issues).map(({ id, place }) => {
    const lines = place?.lines.map((goesOn) => (goesOn ? "| " : "  ")).join("") ?? "";
    const elbow = place?.isLast === null ? "" : place?.isLast ? "L " : "+ ";
    return `${lines}${elbow}${id}`;
  });
}

test("sub-issues are under their parent, each once, in the order of the list", () => {
  const issues = [
    issue(131, 119),
    issue(130, 119, [129]),
    issue(129, 119),
    issue(128, 119),
    issue(120),
    issue(119),
  ];
  expect(draw(issues)).toEqual(["120", "119", "+ 131", "+ 130", "+ 129", "L 128"]);
});

test("sub-issues nest under sub-issues", () => {
  const issues = [issue(5, 2), issue(4, 1), issue(3, 2), issue(2, 1), issue(1)];
  expect(draw(issues)).toEqual(["1", "+ 4", "L 2", "  + 5", "  L 3"]);
});

test("an issue whose parent is not in the list is a root", () => {
  expect(draw([issue(3, 9), issue(2, 1), issue(1)])).toEqual(["3", "1", "L 2"]);
});

test("issues in a cycle are each shown once", () => {
  expect(draw([issue(3), issue(2, 1), issue(1, 2)])).toEqual(["3", "2", "L 1"]);
});
