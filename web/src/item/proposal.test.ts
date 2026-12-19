import { expect, test } from "bun:test";
import type { Job, Proposal } from "../api/types.ts";
import { canSquash, listApproveProblems, listMergeProblems } from "./proposal.ts";
import { testComment, testCommit } from "./testData.ts";

const proposal: Proposal = {
  kind: "proposal",
  id: 13,
  title: "Add login page",
  body: "",
  bodyHtml: "",
  state: "open",
  isDraft: false,
  isMerged: false,
  branch: "login",
  baseBranch: "main",
  headCommit: "a",
  mergeCommit: null,
  issues: [],
  commits: [],
  verdict: "approved",
  approveBlockers: [],
  mergeability: { status: "mergeable", paths: [] },
  jobs: [],
  reactions: [],
  comments: [testComment(1), testComment(2, { isResolved: true })],
  events: [],
  attachments: [],
  author: { kind: "human", name: "user" },
  revision: 0,
  isDeleted: false,
  createdAt: "2026-01-31T09:00:00Z",
  updatedAt: "2026-01-31T09:00:00Z",
};

test("an approved proposal without conflicts can be merged, even with open comments", () => {
  expect(listMergeProblems(proposal)).toEqual([]);
});

test("every problem is named", () => {
  const blocked: Proposal = {
    ...proposal,
    verdict: null,
    approveBlockers: ["unresolved_comments"],
    mergeability: { status: "conflicting", paths: ["a.ts"] },
  };
  expect(listApproveProblems(blocked)).toEqual(["1 comment to resolve first"]);
  expect(listMergeProblems(blocked)).toEqual([
    "Not approved",
    "1 comment to resolve first",
    "Conflicts with main",
  ]);
});

test("a required trigger stops a merge until the newest commit passes", () => {
  const check: Job = {
    id: 1,
    trigger: "check",
    event: "proposal",
    isRequired: true,
    state: "failed",
    proposal: 13,
    branch: "login",
    commit: "a",
    note: null,
    runs: [],
    createdAt: "2026-01-31T09:00:00Z",
    finishedAt: "2026-01-31T09:01:00Z",
  };
  const problems = (job: Partial<Job>) =>
    listMergeProblems({ ...proposal, jobs: [{ ...check, ...job }] });
  expect(problems({})).toEqual(["check failed"]);
  expect(problems({ isRequired: false })).toEqual([]);
  expect(problems({ commit: "b" })).toEqual(["check has not run on the newest commit"]);
  expect(problems({ state: "running" })).toEqual(["check is running"]);
  expect(problems({ state: "succeeded" })).toEqual([]);
});

test("squashing is offered only with two or more commits on the branch", () => {
  const one = [testCommit("a", 0)];
  const replaced = { ...testCommit("b", 1), isReplaced: true };
  const merge = { ...testCommit("m", 3), isMerge: true };
  expect(canSquash({ commits: one })).toBe(false);
  expect(canSquash({ commits: [...one, replaced] })).toBe(false);
  expect(canSquash({ commits: [...one, merge] })).toBe(false);
  expect(canSquash({ commits: [...one, testCommit("c", 2)] })).toBe(true);
});
