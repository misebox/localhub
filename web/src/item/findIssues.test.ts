import { expect, test } from "bun:test";
import type { IssueSummary } from "../api/types.ts";
import { findIssues } from "./findIssues.ts";

function issue(id: number, title: string): IssueSummary {
  return {
    id,
    kind: "issue",
    title,
    state: "open",
    blockedReason: null,
    blockedBy: [],
    issueType: null,
    parentId: null,
    labels: [],
    branches: [],
    dependsOn: [],
    waitsFor: [],
    commentCount: 0,
    unresolvedCount: 0,
    createdAt: "2026-01-31T09:00:00Z",
    updatedAt: "2026-01-31T09:00:00Z",
  };
}

const issues = [issue(31, "Add login"), issue(12, "Fix error 31"), issue(3, "Write docs")];

function find(query: string, excluded: number[] = []): number[] {
  return findIssues(issues, query, excluded).map(({ id }) => id);
}

test("finds issues by number or title", () => {
  expect(find("")).toEqual([31, 12, 3]);
  expect(find("#3")).toEqual([31, 3]);
  expect(find("31")).toEqual([31, 12]);
  expect(find(" LOGIN ")).toEqual([31]);
});

test("leaves out the excluded issues", () => {
  expect(find("3", [31])).toEqual([12, 3]);
});
