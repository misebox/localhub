import type { IssueSummary, ProposalSummary } from "../src/api/types.ts";

const issue = (
  id: number,
  title: string,
  rest: Partial<Omit<IssueSummary, "id" | "title" | "kind">> = {},
): IssueSummary => ({
  kind: "issue",
  id,
  title,
  state: "open",
  branches: [],
  waitsFor: [],
  commentCount: 0,
  unresolvedCount: 0,
  createdAt: minutesAfterStart(id * 600),
  updatedAt: minutesAfterStart(id * 600 + 45),
  ...rest,
});

const proposal = (
  id: number,
  title: string,
  rest: Partial<Omit<ProposalSummary, "id" | "title" | "kind">> = {},
): ProposalSummary => ({
  kind: "proposal",
  id,
  title,
  state: "open",
  branch: `feature/proposal-${id}`,
  issues: [],
  verdict: null,
  mergeability: "mergeable",
  commentCount: 0,
  unresolvedCount: 0,
  createdAt: minutesAfterStart(id * 600),
  updatedAt: minutesAfterStart(id * 600 + 90),
  ...rest,
});

function minutesAfterStart(minutes: number): string {
  const start = Date.UTC(2026, 10, 1);
  return new Date(start + minutes * 60_000).toISOString().replace(".000Z", "Z");
}

const FINISHED_PAIRS = 55;

const finishedItems = Array.from({ length: FINISHED_PAIRS }, (_, i) => {
  const issueId = i * 2 + 1;
  return [
    issue(issueId, `Finished task ${i + 1}`, {
      state: "closed",
      branches: [`feature/issue-${issueId}`],
    }),
    proposal(issueId + 1, `Finish task ${i + 1}`, {
      state: i % 9 === 0 ? "closed" : "merged",
      branch: `feature/issue-${issueId}`,
      issues: [issueId],
      verdict: i % 9 === 0 ? "changes_requested" : "approved",
      mergeability: "unknown",
      commentCount: i % 5,
    }),
  ];
}).flat();

export const ITEMS: readonly (IssueSummary | ProposalSummary)[] = [
  ...finishedItems,
  issue(111, "Add a login page", {
    branches: ["feature/issue-111-login", "feature/issue-111-login-api"],
    commentCount: 2,
    unresolvedCount: 1,
  }),
  issue(112, "ログイン画面の入力チェックを直す", { waitsFor: [111] }),
  proposal(113, "Add the login form", {
    branch: "feature/issue-111-login",
    issues: [111],
    verdict: "changes_requested",
    commentCount: 5,
    unresolvedCount: 2,
  }),
  proposal(114, "Add the login API", {
    branch: "feature/issue-111-login-api",
    issues: [111],
    verdict: "approved",
    mergeability: "conflicting",
    commentCount: 1,
  }),
  issue(115, "Wait for the new certificate", {
    state: "blocked",
    branches: ["feature/issue-115-certificate"],
  }),
  proposal(116, "Session storage: which store to use", {
    state: "draft",
    branch: null,
    mergeability: "unknown",
    commentCount: 3,
    unresolvedCount: 3,
  }),
  issue(117, "Escape <script> & friends in titles"),
  proposal(
    118,
    "Read the base branch from the config when the repository has neither main nor master",
    {
      branch: "feature/issue-117-a-rather-long-branch-name-for-narrow-screens",
      issues: [111, 117],
    },
  ),
];
