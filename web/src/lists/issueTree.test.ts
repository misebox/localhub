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

test("issues are under the one they depend on, in the order of the list", () => {
  const issues = [issue(5), issue(4, [2]), issue(3, [1]), issue(2, [1]), issue(1)];
  expect(draw(issues)).toEqual(["5", "1", "+ 3", "L 2", "  L 4"]);
});

test("an issue with two dependencies is under both, and what follows it only once", () => {
  const issues = [issue(1), issue(2, [1]), issue(3, [1]), issue(4, [2, 3]), issue(5, [4])];
  expect(draw(issues)).toEqual(["1", "+ 2", "| L 4", "|   L 5", "L 3", "  L 4*"]);
});

test("an issue whose dependency is not in the list is a root", () => {
  expect(draw([issue(2, [1])])).toEqual(["2"]);
});
