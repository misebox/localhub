export type ItemKind = "issue" | "proposal";
export type IssueState = "open" | "blocked" | "closed";
export type ProposalState = "draft" | "open" | "merged" | "closed";
export type Verdict = "approved" | "changes_requested";
export type Mergeability = "mergeable" | "conflicting" | "unknown";

export interface Author {
  kind: "human" | "agent";
  name: string;
}

interface SummaryBase {
  id: number;
  title: string;
  commentCount: number;
  unresolvedCount: number;
  createdAt: string;
  updatedAt: string;
}

export interface IssueSummary extends SummaryBase {
  kind: "issue";
  state: IssueState;
  branches: string[];
  /** Issues it depends on that are not closed. */
  waitsFor: number[];
}

export interface ProposalSummary extends SummaryBase {
  kind: "proposal";
  state: ProposalState;
  branch: string | null;
  issues: number[];
  /** The last verdict, or null if there is none for the newest commit. */
  verdict: Verdict | null;
  mergeability: Mergeability;
}

export interface ItemList<T extends IssueSummary | ProposalSummary> {
  items: T[];
  page: number;
  perPage: number;
  total: number;
  /** Items in each state that match the other filters. */
  counts: Record<string, number>;
}

export interface ItemRef {
  id: number;
  title: string;
  state: IssueState | ProposalState;
}

export type ReactionKind = "ok" | "not_sure" | "explain" | "what" | "done";

export interface Reaction {
  kind: ReactionKind;
  authors: Author[];
}

/** Where a line comment is. */
export interface CommentPosition {
  path: string;
  line: number | null;
  /** The same place in the newest commit; null if the line is gone. */
  currentPath: string | null;
  currentLine: number | null;
  isOutdated: boolean;
  /** The lines up to `line` as they were in the comment's commit. */
  excerpt: { number: number; html: string }[];
}

export interface Comment {
  number: number;
  /** The comment it replies to. */
  parent: number | null;
  category: string | null;
  /** Null once deleted, like bodyHtml. */
  body: string | null;
  bodyHtml: string | null;
  /** The newest commit of the proposal when it was written. */
  commit: string | null;
  position: CommentPosition | null;
  reactions: Reaction[];
  isResolved: boolean;
  author: Author;
  /** How many times it was edited. */
  revision: number;
  isDeleted: boolean;
  createdAt: string;
}

export type ItemEventKind =
  | "approved"
  | "changes_requested"
  | "resolved"
  | "unresolved"
  | "blocked"
  | "unblocked"
  | "closed"
  | "reopened"
  | "readied"
  | "drafted"
  | "merged"
  | "branch_started"
  | "branch_deleted"
  | "deleted";

export interface ItemEvent {
  id: number;
  kind: ItemEventKind;
  /** The comment it is about, or null for the item itself. */
  comment: number | null;
  /** The newest commit of the proposal at that time. */
  commit: string | null;
  /** The reason for `blocked`, the branch for `branch_started` and `branch_deleted`,
   * the state before for `closed`. */
  detail: string | null;
  author: Author;
  createdAt: string;
}

export interface Attachment {
  id: number;
  name: string;
  mediaType: string;
  size: number;
  url: string;
  author: Author;
}

interface ItemBase {
  id: number;
  title: string;
  /** Null once deleted, like bodyHtml. */
  body: string | null;
  bodyHtml: string | null;
  reactions: Reaction[];
  comments: Comment[];
  events: ItemEvent[];
  attachments: Attachment[];
  author: Author;
  /** How many times it was edited. */
  revision: number;
  isDeleted: boolean;
  createdAt: string;
  updatedAt: string;
}

export interface Issue extends ItemBase {
  kind: "issue";
  state: IssueState;
  blockedReason: string | null;
  branches: { name: string; baseBranch: string }[];
  proposals: ItemRef[];
  dependsOn: ItemRef[];
  /** Issues that depend on it. */
  dependents: ItemRef[];
}

export interface Commit {
  hash: string;
  subject: string;
  committedAt: string;
  /** Whether a rebase or an amend took it out of the branch. */
  isReplaced: boolean;
}

export interface Proposal extends ItemBase {
  kind: "proposal";
  state: ProposalState;
  branch: string | null;
  baseBranch: string;
  headCommit: string | null;
  mergeCommit: string | null;
  issues: ItemRef[];
  commits: Commit[];
  /** The last verdict, or null if there is none for the newest commit. */
  verdict: Verdict | null;
  /** Error codes of what stops an approval, such as `unresolved_comments`. */
  approveBlockers: string[];
  mergeability: {
    status: Mergeability;
    /** The files with conflicts. */
    paths: string[];
  };
}

export interface MergeOptions {
  squash: boolean;
  keepOpen: boolean;
  deleteBranch: boolean;
}

export type Item = Issue | Proposal;

/** A text before an edit or a deletion. Title is null for a comment. */
export interface Revision {
  title: string | null;
  body: string;
  replacedAt: string;
}

export interface AttachmentPreview {
  sourceHtml: string;
  /** The formatted text of a Markdown file, or null for other files. */
  bodyHtml: string | null;
}

export interface Repository {
  name: string;
  userName: string;
  settings: {
    baseBranch: string;
    requireResolved: boolean;
    deleteBranchOnMerge: boolean;
  };
}
