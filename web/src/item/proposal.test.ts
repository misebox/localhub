import { expect, test } from "bun:test";
import type { Job, Proposal } from "../api/types.ts";
import {
  canSquash,
  defaultRemoteBase,
  draftOnlyReason,
  listApproveProblems,
  listBaseChoices,
  listBranchChoices,
  listMergeProblems,
  listPublishProblems,
  stalenessOf,
} from "./proposal.ts";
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
  publishedUrl: null,
  branch: "login",
  baseBranch: "main",
  headCommit: "a",
  mergeCommit: null,
  issues: [],
  commits: [],
  verdict: "approved",
  approveBlockers: [],
  mergeBlockers: [],
  mergeability: { status: "mergeable", paths: [] },
  isBehindBase: false,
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

test("a proposal with a branch is published once", () => {
  expect(listPublishProblems(proposal)).toEqual([]);
  expect(listPublishProblems({ ...proposal, headCommit: null })).toEqual([
    "The branch was not found",
  ]);
  const publishedUrl = "https://github.com/o/r/pull/1";
  expect(listPublishProblems({ ...proposal, publishedUrl })).toEqual(["Published already"]);
});

test("only a draft pull request is made of a draft or an unapproved proposal", () => {
  expect(draftOnlyReason(proposal)).toBeNull();
  expect(draftOnlyReason({ ...proposal, verdict: null })).toBe("Not approved");
  expect(draftOnlyReason({ ...proposal, isDraft: true })).toBe("The proposal is a draft");
});

test("the pull request merges into the proposal's base if the remote has it", () => {
  expect(defaultRemoteBase(proposal, ["dev", "main"])).toBe("main");
  expect(defaultRemoteBase(proposal, ["dev"])).toBe("");
});

test("every problem is named", () => {
  const blocked: Proposal = {
    ...proposal,
    verdict: null,
    approveBlockers: ["unresolved_comments"],
    mergeBlockers: [
      { code: "not_approved", message: "#13 is not approved at its newest commit" },
      { code: "unresolved_comments", message: "unresolved comments: #13.1" },
      { code: "check_not_passed", message: "#13: the trigger check is required and is not run" },
    ],
    mergeability: { status: "conflicting", paths: ["a.ts"] },
  };
  expect(listApproveProblems(blocked)).toEqual(["1 comment to resolve first"]);
  expect(listMergeProblems(blocked)).toEqual([
    "Not approved",
    "1 comment to resolve first",
    "the trigger check is required and is not run",
    "Conflicts with main",
  ]);
});

test("a success says less once the base branch moved on", () => {
  const job: Job = {
    id: 1,
    trigger: "check",
    event: "proposal",
    isRequired: true,
    state: "succeeded",
    proposal: 13,
    branch: "login",
    commit: "a",
    note: null,
    runs: [],
    createdAt: "2026-01-31T09:00:00Z",
    finishedAt: "2026-01-31T09:01:00Z",
  };
  const behind: Proposal = { ...proposal, isBehindBase: true };
  const conflicting: Proposal = {
    ...behind,
    mergeability: { status: "conflicting", paths: ["a.ts"] },
  };
  expect(stalenessOf(proposal, job)).toBeNull();
  expect(stalenessOf(behind, job)).toEqual({ isOutdated: false, reason: "main has moved since" });
  expect(stalenessOf(conflicting, job)).toEqual({
    isOutdated: true,
    reason: "conflicts with main",
  });
  expect(stalenessOf(conflicting, { ...job, state: "failed" })).toBeNull();
  expect(stalenessOf(conflicting, { ...job, commit: "older" })).toBeNull();
  expect(stalenessOf(conflicting, { ...job, event: "closed" })).toBeNull();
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

test("a proposal can take any branch but its base and those of other open proposals", () => {
  const branches = [
    { name: "main", proposal: null },
    { name: "login", proposal: 13 },
    { name: "form", proposal: 14 },
    { name: "idea", proposal: null },
  ];
  expect(listBranchChoices(proposal, branches)).toEqual(["login", "idea"]);
  expect(listBranchChoices({ ...proposal, branch: "gone" }, branches)).toEqual([
    "gone",
    "login",
    "idea",
  ]);
  expect(listBranchChoices({ ...proposal, branch: null }, branches)).toEqual(["login", "idea"]);
});

test("a proposal can merge into any branch but its own", () => {
  expect(listBaseChoices(proposal, ["dev", "login", "main"])).toEqual(["dev", "main"]);
  expect(listBaseChoices(proposal, ["dev", "login"])).toEqual(["main", "dev"]);
});
