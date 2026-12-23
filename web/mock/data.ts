import { createHash } from "node:crypto";
import type {
  Attachment,
  Author,
  Comment,
  Commit,
  IssueType,
  ItemEvent,
  ItemKind,
  ItemState,
  Label,
  Mergeability,
  Pattern,
  ReactionKind,
  Revision,
  Verdict,
} from "../src/api/types.ts";

export const USER: Author = { kind: "human", name: "user" };
export const AGENT: Author = { kind: "agent", name: "claude-code" };

export type CommentRecord = Omit<Comment, "bodyHtml" | "body" | "reactions" | "position"> & {
  body: string;
  /** A line of its commit. */
  position: { path: string; line: number } | null;
};
export interface ReactionRecord {
  /** Null for the item itself. */
  comment: number | null;
  kind: ReactionKind;
  author: Author;
}
export type RevisionRecord = Revision & { comment: number | null };
export type AttachmentRecord = Omit<Attachment, "url"> & { content: Uint8Array<ArrayBuffer> };

/** An issue or a proposal; parts of the other kind stay at their default. */
export interface ItemRecord {
  id: number;
  kind: ItemKind;
  title: string;
  body: string;
  state: ItemState;
  author: Author;
  isDeleted: boolean;
  comments: CommentRecord[];
  events: ItemEvent[];
  attachments: AttachmentRecord[];
  revisions: RevisionRecord[];
  reactions: ReactionRecord[];
  createdAt: string;
  updatedAt: string;
  blockedReason: string | null;
  issueType: IssueType | null;
  /** Shared with the other issues that have them. */
  labels: Label[];
  branches: string[];
  dependsOn: number[];
  /** Either side may have the link. */
  related: number[];
  parent: number | null;
  isDraft: boolean;
  branch: string | null;
  baseBranch: string;
  issues: number[];
  verdict: Verdict | null;
  mergeability: Mergeability;
  conflictPaths: string[];
  commits: Commit[];
  /** Set when it was merged. */
  mergeCommit: string | null;
  /** Set when it was published as a pull request. */
  publishedUrl: string | null;
}

type Draft = Partial<Omit<ItemRecord, "id" | "kind" | "title">>;

/** As src/resources/proposal-template.md. */
export const PROPOSAL_TEMPLATE = `## What

What changes, in a few lines or a list.

## Why

The reason: the issue, a bug, a request.

## Tests

What was run and what was checked. For a change on screen, a screenshot.
`;

export const PATTERNS: readonly Pattern[] = [
  {
    id: "p002",
    context: "test",
    pattern: "Reset the clock after each test that sets it",
    addedOn: "2026-08-20",
  },
  {
    id: "p001",
    context: "general",
    pattern: "Run the formatter before a commit",
    addedOn: "2026-08-12",
  },
];

export const newRecord = (id: number, kind: ItemKind, title: string, draft: Draft): ItemRecord => ({
  id,
  kind,
  title,
  body: "",
  state: "open",
  author: USER,
  isDeleted: false,
  comments: [],
  events: [],
  attachments: [],
  revisions: [],
  reactions: [],
  createdAt: minutesAfterStart(id * 600),
  updatedAt: minutesAfterStart(id * 600 + 90),
  blockedReason: null,
  issueType: null,
  labels: [],
  branches: [],
  dependsOn: [],
  related: [],
  parent: null,
  isDraft: false,
  branch: null,
  baseBranch: "main",
  issues: [],
  verdict: null,
  mergeability: "unknown",
  conflictPaths: [],
  commits: [],
  mergeCommit: null,
  publishedUrl: null,
  ...draft,
});

const issue = (id: number, title: string, draft: Draft = {}) =>
  newRecord(id, "issue", title, draft);

const proposal = (id: number, title: string, draft: Draft = {}) =>
  newRecord(id, "proposal", title, { author: AGENT, mergeability: "mergeable", ...draft });

export function minutesAfterStart(minutes: number): string {
  const start = Date.UTC(2026, 7, 1);
  return new Date(start + minutes * 60_000).toISOString().replace(".000Z", "Z");
}

/** Comments numbered from 1, ten minutes apart. */
function comments(itemId: number, drafts: Partial<CommentRecord>[]): CommentRecord[] {
  return drafts.map((draft, i) => ({
    number: i + 1,
    parent: null,
    category: null,
    body: "",
    commit: null,
    position: null,
    isResolved: false,
    author: USER,
    revision: 0,
    isDeleted: false,
    createdAt: minutesAfterStart(itemId * 600 + (i + 1) * 10),
    ...draft,
  }));
}

let nextEventId = 1;

export function newEvent(
  kind: ItemEvent["kind"],
  createdAt: string,
  rest: Partial<ItemEvent> = {},
): ItemEvent {
  return {
    id: nextEventId++,
    kind,
    comment: null,
    commit: null,
    detail: null,
    author: USER,
    createdAt,
    ...rest,
  };
}

/** A made-up hash that is the same every time. */
export function fakeHash(seed: string): string {
  return createHash("sha1").update(seed).digest("hex");
}

function commit(itemId: number, minute: number, subject: string, isReplaced = false): Commit {
  const committedAt = minutesAfterStart(itemId * 600 + minute);
  return {
    hash: fakeHash(`${itemId} ${subject}`),
    subject,
    committedAt,
    isReplaced,
    isMerge: false,
  };
}

/** A commit that merged the base branch into the branch. */
function mergeOfBase(itemId: number, minute: number, branch: string): Commit {
  return { ...commit(itemId, minute, `Merge main into ${branch}`), isMerge: true };
}

const LOGIN_FORM_COMMITS = [
  commit(113, 0, "Add the form", true),
  commit(113, 2, "Add the login form"),
  commit(113, 35, "Check the input"),
];
const [, FORM_COMMIT = "", CHECK_COMMIT = ""] = LOGIN_FORM_COMMITS.map(({ hash }) => hash);

const FINISHED_PAIRS = 55;

const finishedItems = () =>
  Array.from({ length: FINISHED_PAIRS }, (_, i) => {
    const issueId = i * 2 + 1;
    const isRejected = i % 9 === 0;
    return [
      issue(issueId, `Finished task ${i + 1}`, {
        state: "closed",
        branches: [`feature/issue-${issueId}`],
        parent: issueId === 1 ? 111 : null,
        events: [newEvent("closed", minutesAfterStart(issueId * 600 + 80))],
      }),
      proposal(issueId + 1, `Finish task ${i + 1}`, {
        state: "closed",
        branch: `feature/issue-${issueId}`,
        issues: [issueId],
        verdict: isRejected ? "changes_requested" : "approved",
        mergeability: "unknown",
        commits: [commit(issueId + 1, 1, `Finish task ${i + 1}`)],
        mergeCommit: isRejected ? null : fakeHash(`merge ${issueId + 1}`),
        comments: comments(
          issueId + 1,
          Array.from({ length: i % 5 }, (__, n) => ({ body: `Note ${n + 1}`, isResolved: true })),
        ),
      }),
    ];
  }).flat();

const LOGIN_PAGE_BODY = `Users cannot sign in yet. Add a page with a form.

- Ask for an email address and a password
- Show the error next to its field
- Keep the session for 30 days

![Sketch of the form](/files/1/sketch.svg) <img src="/files/1/sketch.svg" alt="Sketch of the form" width="160">

The session store is discussed in #116.

\`\`\`ts
const session = await signIn({ email, password });
\`\`\``;

const SKETCH = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 320 180" width="640" height="360">
<rect width="320" height="180" fill="#f5f6fa"/>
<rect x="60" y="40" width="200" height="26" rx="6" fill="#fff" stroke="#cfd3e0"/>
<rect x="60" y="78" width="200" height="26" rx="6" fill="#fff" stroke="#cfd3e0"/>
<rect x="60" y="116" width="200" height="26" rx="6" fill="#3a45d6"/>
</svg>
`;

const attachment = (id: number, name: string, mediaType: string, text: string) => {
  const content = new TextEncoder().encode(text);
  return { id, name, mediaType, size: content.length, author: USER, content };
};

/** A new copy each time, so that tests do not share changes. */
export function createItems(): ItemRecord[] {
  const login: Label = { name: "ログイン", color: "red" };
  const ui: Label = { name: "UI", color: "magenta" };
  return [
    ...finishedItems(),
    issue(111, "Add a login page", {
      issueType: "feature",
      labels: [login, ui],
      reactions: [
        { comment: null, kind: "ok", author: AGENT },
        { comment: 1, kind: "explain", author: AGENT },
        { comment: 2, kind: "ok", author: USER },
        { comment: 4, kind: "done", author: AGENT },
      ],
      body: LOGIN_PAGE_BODY,
      branches: ["feature/issue-111-login", "feature/issue-111-login-api"],
      comments: comments(111, [
        { body: "Should the form also offer a sign-up link?" },
        { body: "Not yet. Sign-up is a separate issue.", parent: 1, author: AGENT },
        { body: "Use the same error text for both fields, see #113.1.", isResolved: true },
        { body: "ログイン後は元のページに戻す。", author: AGENT, revision: 1 },
        { body: "Wrong issue", isDeleted: true },
      ]),
      events: [
        newEvent("branch_started", minutesAfterStart(111 * 600 + 5), {
          detail: "feature/issue-111-login",
          author: AGENT,
        }),
        newEvent("blocked", minutesAfterStart(111 * 600 + 12), {
          detail: "Waiting for the design",
        }),
        newEvent("unblocked", minutesAfterStart(111 * 600 + 25)),
        newEvent("resolved", minutesAfterStart(111 * 600 + 45), { comment: 3 }),
        newEvent("deleted", minutesAfterStart(111 * 600 + 55), { comment: 5 }),
      ],
      attachments: [
        attachment(1, "sketch.svg", "image/svg+xml", SKETCH),
        attachment(2, "notes.md", "text/markdown", "## Fields\n\n- Email\n- Password\n"),
        attachment(3, "login.ts", "text/plain", "export function signIn() {\n  return null;\n}\n"),
      ],
      revisions: [
        {
          comment: 4,
          title: null,
          body: "ログイン後はトップに移動する。",
          replacedBy: USER,
          replacedAt: minutesAfterStart(111 * 600 + 50),
        },
        {
          comment: 5,
          title: null,
          body: "Wrong issue",
          replacedBy: USER,
          replacedAt: minutesAfterStart(111 * 600 + 55),
        },
      ],
    }),
    issue(112, "ログイン画面の入力チェックを直す", {
      issueType: "bug",
      labels: [login],
      body: "空のメールアドレスで送信できてしまう。",
      dependsOn: [111],
      parent: 111,
      events: [
        newEvent("asked", minutesAfterStart(112 * 600 + 10), { detail: "この直し方でいいか見て" }),
        newEvent("seen", minutesAfterStart(112 * 600 + 11), { author: AGENT }),
      ],
    }),
    proposal(113, "Add the login form", {
      body: "Adds the form of #111.",
      branch: "feature/issue-111-login",
      issues: [111],
      verdict: null,
      commits: LOGIN_FORM_COMMITS,
      comments: comments(113, [
        {
          body: "No input check",
          category: "security",
          author: AGENT,
          commit: FORM_COMMIT,
          position: { path: "src/login.ts", line: 12 },
          isResolved: true,
        },
        { body: "Added in the next commit.", parent: 1, commit: FORM_COMMIT },
        {
          body: "The name `d` is hard to understand",
          category: "style",
          author: AGENT,
          commit: FORM_COMMIT,
          position: { path: "src/login.ts", line: 30 },
        },
        { body: "Empty text should be refused too", commit: CHECK_COMMIT },
      ]),
      events: [
        newEvent("changes_requested", minutesAfterStart(113 * 600 + 31), { commit: FORM_COMMIT }),
        newEvent("resolved", minutesAfterStart(113 * 600 + 37), {
          comment: 1,
          commit: CHECK_COMMIT,
        }),
      ],
    }),
    proposal(114, "Add the login API", {
      branch: "feature/issue-111-login-api",
      issues: [111],
      verdict: "approved",
      commits: [commit(114, 1, "Add the login API")],
      events: [
        newEvent("approved", minutesAfterStart(114 * 600 + 20), {
          commit: fakeHash("114 Add the login API"),
        }),
        newEvent("published", minutesAfterStart(114 * 600 + 25), {
          detail: "https://github.com/example/app/pull/12",
        }),
      ],
      publishedUrl: "https://github.com/example/app/pull/12",
    }),
    issue(115, "Wait for the new certificate", {
      issueType: "chore",
      blockedReason: "The certificate arrives on Monday",
      branches: ["feature/issue-115-certificate"],
      parent: 111,
      author: AGENT,
    }),
    proposal(116, "Session storage: which store to use", {
      isDraft: true,
      mergeability: "unknown",
      comments: comments(116, [{ body: "Cookies?" }, { body: "A table?" }, { body: "Redis?" }]),
      events: [
        newEvent("asked", minutesAfterStart(116 * 600 + 40), {
          detail: "Compare the three stores",
        }),
      ],
    }),
    issue(117, "Escape <script> & friends in titles", {
      body: "<script>console.log('raw HTML must not run')</script>",
    }),
    proposal(
      118,
      "Read the base branch from the config when the repository has neither main nor master",
      {
        branch: "feature/issue-117-a-rather-long-branch-name-for-narrow-screens",
        issues: [111, 117],
        commits: [
          commit(118, 1, "Read the base branch from the config"),
          mergeOfBase(118, 30, "feature/issue-117-a-rather-long-branch-name-for-narrow-screens"),
        ],
      },
    ),
  ];
}
