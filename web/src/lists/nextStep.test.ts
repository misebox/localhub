import { expect, test } from "bun:test";
import type { ProposalSummary } from "../api/types.ts";
import { nextStep } from "./nextStep.ts";

const proposal: ProposalSummary = {
  kind: "proposal",
  id: 13,
  title: "Add login page",
  state: "open",
  isDraft: false,
  isMerged: false,
  publishedUrl: null,
  branch: "login",
  issues: [],
  verdict: null,
  mergeability: "mergeable",
  commentCount: 0,
  unresolvedCount: 0,
  createdAt: "2026-01-31T09:00:00Z",
  updatedAt: "2026-01-31T09:00:00Z",
};
const labelOf = (change: Partial<ProposalSummary>) => nextStep({ ...proposal, ...change }).label;

test("an open proposal goes from review to merge", () => {
  expect(labelOf({})).toBe("Review");
  expect(labelOf({ unresolvedCount: 1 })).toBe("Resolve 1 comment");
  expect(labelOf({ verdict: "approved" })).toBe("Merge");
  expect(nextStep(proposal).href).toBe("/proposals/13/files");
});

test("a published proposal is merged on GitHub", () => {
  const publishedUrl = "https://github.com/o/r/pull/12";
  expect(nextStep({ ...proposal, verdict: "approved", publishedUrl })).toEqual({
    label: "Merge on GitHub",
    href: null,
  });
});

test("conflicts come before comments, as solving them makes a new commit", () => {
  expect(labelOf({ mergeability: "conflicting", unresolvedCount: 2 })).toBe("Resolve conflicts");
});

test("after a request for changes there is nothing to do", () => {
  const step = nextStep({ ...proposal, verdict: "changes_requested", unresolvedCount: 2 });
  expect(step).toEqual({ label: "Waiting for changes", href: null });
});

test("a draft cannot be reviewed or merged", () => {
  expect(labelOf({ isDraft: true })).toBe("Finish the draft");
  expect(labelOf({ isDraft: true, unresolvedCount: 3 })).toBe("Resolve 3 comments");
});
