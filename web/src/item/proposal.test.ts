import { expect, test } from "bun:test";
import type { Job, Proposal } from "../api/types.ts";
import { listApproveProblems, listMergeProblems, stateBeforeClose } from "./proposal.ts";
import { testComment, testEvent } from "./testData.ts";

const proposal: Proposal = {
  kind: "proposal",
  id: 13,
  title: "Add login page",
  body: "",
  bodyHtml: "",
  state: "open",
  branch: "login",
  baseBranch: "main",
  headCommit: "a",
  mergeCommit: null,
  issues: [],
  commits: [],
  verdict: "approved",
  approveBlockers: [],
  mergeability: { status: "mergeable", paths: [] },
  check: null,
  isCheckRequired: false,
  afterMerge: null,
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

test("a required Proposal Check stops a merge until the newest commit passes", () => {
  const check: Job = {
    id: 1,
    state: "failed",
    proposal: 13,
    commit: "a",
    note: null,
    runs: [],
    createdAt: "2026-01-31T09:00:00Z",
    finishedAt: "2026-01-31T09:01:00Z",
  };
  const required = { ...proposal, isCheckRequired: true };
  expect(listMergeProblems({ ...proposal, check })).toEqual([]);
  expect(listMergeProblems(required)).toEqual(["Proposal Check has not run on the newest commit"]);
  expect(listMergeProblems({ ...required, check })).toEqual(["Proposal Check failed"]);
  expect(listMergeProblems({ ...required, check: { ...check, commit: "b" } })).toEqual([
    "Proposal Check has not run on the newest commit",
  ]);
  expect(listMergeProblems({ ...required, check: { ...check, state: "succeeded" } })).toEqual([]);
});

test("a proposal reopens to the state before its last close", () => {
  const events = [testEvent(1, { detail: "open" }), testEvent(2, { detail: "draft" })];
  expect(stateBeforeClose(events)).toBe("draft");
  expect(stateBeforeClose(events.slice(0, 1))).toBe("open");
});
