export type ItemKind = "issue" | "proposal";
export type ItemState = "open" | "closed";
/** What an item is besides its state: blocked and draft are open, merged is closed,
 * published is open until it is closed. */
export type ItemMark = "blocked" | "draft" | "merged" | "published";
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

export const ISSUE_TYPES = [
  "bug",
  "feature",
  "refactor",
  "docs",
  "design",
  "test",
  "chore",
  "research",
  "appearance",
] as const;
export type IssueType = (typeof ISSUE_TYPES)[number];

/** The colors a label can have, in the order new labels get them. */
export const LABEL_COLORS = [
  "red",
  "orange",
  "amber",
  "yellow",
  "lime",
  "green",
  "emerald",
  "teal",
  "cyan",
  "sky",
  "blue",
  "indigo",
  "violet",
  "purple",
  "magenta",
  "rose",
] as const;
export type LabelColor = (typeof LABEL_COLORS)[number];

export interface Label {
  name: string;
  color: LabelColor;
}

export interface LabelEntry extends Label {
  /** Issues with it that are not deleted. */
  issueCount: number;
}

export interface LabelList {
  labels: LabelEntry[];
  colors: LabelColor[];
  maxCount: number;
  /** The most characters a name has. */
  maxName: number;
}

export interface IssueSummary extends SummaryBase {
  kind: "issue";
  state: ItemState;
  /** Null unless it has a blocked mark of its own. */
  blockedReason: string | null;
  /** The blocked issues it waits for, directly or through others, which block it too. */
  blockedBy: number[];
  /** Null until it is classified. */
  issueType: IssueType | null;
  /** The issue it is a sub-issue of. */
  parentId: number | null;
  /** By name. */
  labels: Label[];
  branches: string[];
  dependsOn: number[];
  /** Those of `dependsOn` that are not closed. */
  waitsFor: number[];
}

export interface ProposalSummary extends SummaryBase {
  kind: "proposal";
  state: ItemState;
  isDraft: boolean;
  isMerged: boolean;
  /** The pull request it was published as. */
  publishedUrl: string | null;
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
  counts: Record<ItemState | "all", number>;
}

export interface ItemRef {
  id: number;
  title: string;
  state: ItemState;
  mark: ItemMark | null;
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
  | "verdict_withdrawn"
  | "resolved"
  | "unresolved"
  | "blocked"
  | "unblocked"
  | "closed"
  | "reopened"
  | "readied"
  | "drafted"
  | "merged"
  /** The detail is the URL of the pull request. */
  | "published"
  /** The detail is the branch before and the new one, split by a space. */
  | "base_changed"
  | "branch_started"
  | "branch_deleted"
  | "deleted"
  | "asked"
  | "ask_cancelled"
  | "seen"
  | "typed"
  /** The detail is the name of the label. */
  | "labeled"
  | "unlabeled";

export interface ItemEvent {
  id: number;
  kind: ItemEventKind;
  /** The comment it is about, or null for the item itself. */
  comment: number | null;
  /** The newest commit of the proposal at that time. */
  commit: string | null;
  /** The reason for `blocked`, the branch for `branch_started` and `branch_deleted`,
   * the mark before, or `open`, for `closed`, the note for `asked`, the type for `typed`
   * (null when it was cleared), the branch before and the new one for `base_changed`. */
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
  state: ItemState;
  issueType: IssueType | null;
  /** By name. */
  labels: Label[];
  /** As in IssueSummary. */
  blockedReason: string | null;
  blockedBy: number[];
  branches: { name: string; baseBranch: string }[];
  proposals: ItemRef[];
  dependsOn: ItemRef[];
  /** Issues that depend on it. */
  dependents: ItemRef[];
  /** Linked issues without a dependency. */
  related: ItemRef[];
  /** The issue it is under. */
  parent: ItemRef | null;
  /** Issues under it. */
  subIssues: ItemRef[];
}

export interface Commit {
  hash: string;
  subject: string;
  committedAt: string;
  /** Whether a rebase or an amend took it out of the branch. */
  isReplaced: boolean;
  /** Whether it has two or more parents. */
  isMerge: boolean;
}

export interface Proposal extends ItemBase {
  kind: "proposal";
  state: ItemState;
  isDraft: boolean;
  isMerged: boolean;
  /** The pull request it was published as; it is merged there. */
  publishedUrl: string | null;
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
  /** What stops a merge besides conflicts; empty unless it is open and no draft. */
  mergeBlockers: { code: string; message: string }[];
  mergeability: {
    status: Mergeability;
    /** The files with conflicts. */
    paths: string[];
  };
  /** Whether the base branch has commits that the branch does not; false once closed. */
  isBehindBase: boolean;
  /** The newest job of each trigger for the proposal. */
  jobs: Job[];
}

/** What merging the base branch into the branch of a proposal did. */
export interface BranchUpdate {
  /** `conflicts` changed nothing. */
  outcome: "merged" | "up_to_date" | "conflicts";
  /** The new tip of the branch after `merged`. */
  commit: string | null;
  /** The files with conflicts. */
  paths: string[];
}

export interface DiffLine {
  kind: "context" | "added" | "removed";
  oldNumber: number | null;
  newNumber: number | null;
  html: string;
}

export interface DiffHunk {
  lines: DiffLine[];
}

export interface FileDiff {
  path: string;
  /** The name before, if the file was renamed. */
  oldPath: string | null;
  change: "added" | "modified" | "deleted" | "renamed";
  /** The git hash of the file after the change; null if it was deleted. */
  blob: string | null;
  isBinary: boolean;
  addedCount: number;
  removedCount: number;
  /** Why the hunks are left out; null if they are there. */
  folded: DiffFold | null;
  hunks: DiffHunk[];
}

/**
 * generated: a generated, vendored or lock file. large: over the limits of one file.
 * total: over the limit of the whole diff. huge: too large even when asked for by its path.
 */
export type DiffFold = "generated" | "large" | "total" | "huge";

export interface ProposalDiff {
  from: string;
  to: string;
  files: FileDiff[];
}

export interface CommitDetail extends Commit {
  /** The message after the subject. */
  body: string;
  author: string;
  parents: string[];
  files: FileDiff[];
}

/** The commits of a branch, newest first. */
export interface BranchCommits {
  ref: string;
  baseBranch: string;
  /** All that the base branch does not have. */
  ownCommits: Commit[];
  /** One page of those that it has. */
  sharedCommits: Commit[];
  page: number;
  perPage: number;
  /** How many `sharedCommits` there are on all pages. */
  total: number;
}

export interface Tree {
  ref: string;
  path: string;
  entries: { name: string; kind: "directory" | "file" }[];
}

export interface FileContent {
  ref: string;
  path: string;
  size: number;
  /** From the name, such as "image/png". */
  mediaType: string;
  isBinary: boolean;
  /** The highlighted lines; empty for a binary file. */
  lines: string[];
  /** A Markdown file formatted as HTML; null for other files. */
  html: string | null;
}

export type ConflictSide = "branch" | "base";

/** A place that both sides changed. */
export interface TextConflict {
  kind: "conflict";
  /** Its first line in the file of the branch. */
  line: number;
  branch: string;
  base: string;
  /** The text before both changes. */
  origin: string;
}

export interface ConflictFile {
  path: string;
  kind: "text" | "deletion" | "binary" | "unsupported";
  /** The whole file in order; only for `text`. */
  segments: ({ kind: "merged"; text: string } | TextConflict)[];
  /** The side without the file; only for `deletion`. */
  deletedBy: ConflictSide | null;
  /** The commits of each side that changed the file. */
  branchCommits: Commit[];
  baseCommits: Commit[];
}

export interface Conflicts {
  headCommit: string;
  baseCommit: string;
  files: ConflictFile[];
}

export type FileResolution =
  | { path: string; content: string }
  /** The file as it is on that side, which can be without it. */
  | { path: string; side: ConflictSide };

export interface ConflictResolution {
  headCommit: string;
  baseCommit: string;
  files: FileResolution[];
}

export interface MergeOptions {
  squash: boolean;
  keepOpen: boolean;
  deleteBranch: boolean;
}

/** What `GET /api/proposals/<id>/remote-branches` gives: the remote that a pull request
 * goes to, null if there is none, and its branches without "<remote>/" and HEAD. */
export interface RemoteBranches {
  remote: string | null;
  branches: string[];
}

/** What `POST /api/proposals/<id>/publish` takes. */
export interface PublishOptions {
  commit: string | null;
  /** A branch of the remote to merge into; null: the proposal's base branch. */
  base: string | null;
  /** A draft pull request, which needs no approval. */
  isDraft: boolean;
}

export type Item = Issue | Proposal;

/** A text before an edit or a deletion. Title is null for a comment. */
export interface Revision {
  title: string | null;
  body: string;
  /** Who edited or deleted it. */
  replacedBy: Author;
  replacedAt: string;
}

export interface AttachmentPreview {
  sourceHtml: string;
  /** The formatted text of a Markdown file, or null for other files. */
  bodyHtml: string | null;
}

/** A registered project, as the dashboard shows it. */
export interface ProjectSummary {
  name: string;
  /** The name in URLs: "my.app" is "my-app". */
  urlName: string;
  path: string;
  /** Null when the project cannot be opened. */
  repositoryName: string | null;
  isVisible: boolean;
  openIssues: number;
  openProposals: number;
  lastActivityAt: string | null;
  /** Why it cannot be opened. */
  problem: string | null;
  /** Its folder is gone. Only then can it be taken out here. */
  isMissing: boolean;
  /** The lh version that last brought its .localhub/ up to date; empty if none did, null if it cannot be read. */
  version: string | null;
}

/** `GET /api/projects/<name>/size`: the bytes of the files in .localhub/. */
export interface ProjectSize {
  /** Without those in .localhub/worktrees/ and .localhub/cache/. */
  localhubBytes: number;
  /** Those in .localhub/worktrees/. */
  worktreeBytes: number;
  /** Those in .localhub/cache/. */
  cacheBytes: number;
}

/** `POST /api/projects/<name>/clean`: what it cleaned. */
export interface CleanResult {
  /** `.localhub/worktrees/run-1`, `.localhub/cache` */
  cleaned: { path: string; freedBytes: number }[];
  /** What a job uses, left as it is. */
  busy: string[];
  /** What git clean or emptying the cache failed on, and why. */
  failed: { path: string; problem: string }[];
  freedBytes: number;
}

/** `GET /api/update`: what the Update all button would do. */
export interface UpdateStatus {
  /** The version of lh serve that answers. */
  version: string;
  /** The version of the lh installed where lh serve started from; null if it cannot run. */
  installedVersion: string | null;
  /** Where that lh is. */
  path: string;
  /** The names of the projects whose files are older than the installed lh. */
  outdated: string[];
  /** Whether lh serve starts again after the update: the installed lh is newer. */
  restarts: boolean;
}

/**
 * `POST /api/update {project?}`: `lh update` in the outdated projects, or in the one;
 * lh serve starts again if it is older than the installed lh, unless `lh update` failed.
 */
export interface UpdateResult {
  restarts: boolean;
  failures: { name: string; output: string }[];
}

export interface Registration {
  name: string;
  urlName: string;
  isVisible: boolean;
}

/** A request that changed something or failed, as lh serve logs it. */
export interface ActivityEntry {
  at: string;
  method: string;
  /** Without the query; "/auth/…" for the page that sets the token. */
  path: string;
  status: number;
  ms: number;
  /** The URL name of the project the path is about. */
  project: string | null;
}

export interface GlobalSettings {
  port: number;
  strictPort: boolean;
  /** The IANA time zone the pages show times in; empty is the browser's. */
  timeZone: string;
  /** How many commands run at once across all projects; 0 is `defaultMaxRuns`. */
  maxRuns: number;
  /** Half the CPU cores, at least 1. */
  defaultMaxRuns: number;
  /** Where the global config is. */
  path: string;
}

export interface Repository {
  name: string;
  userName: string;
  settings: {
    baseBranch: string;
    /** False: `baseBranch` is main or master, whichever there is. */
    isBaseBranchSet: boolean;
    requireResolved: boolean;
    deleteBranchOnMerge: boolean;
    /** The names of the triggers that must pass before a merge. */
    requiredTriggers: string[];
  };
}

/** A local branch. */
export interface Branch {
  name: string;
  /** What a proposal of it merges into. */
  baseBranch: string;
  /** The issue it was made for. */
  issue: ItemRef | null;
  /** Its draft or open proposal. */
  proposal: number | null;
  lastCommit: Commit;
  /** All its proposals, newest first. */
  proposals: ItemRef[];
  /** The issue it was made for, and those of its proposals. */
  issues: ItemRef[];
  isBase: boolean;
  /** Why it cannot be deleted, or null if it can. */
  deleteBlocker: string | null;
}

export const TRIGGER_EVENTS = ["proposal", "approved", "merged", "closed"] as const;
export type TriggerEvent = (typeof TRIGGER_EVENTS)[number];
export type RunOrigin = "cli" | "shortcut" | "branch" | "trigger";
/** `waiting`: its job has not started, as it waits for a slot or for the job before it. */
export type RunState = "waiting" | "running" | "succeeded" | "failed" | "cancelled" | "interrupted";
export type JobState = RunState;

export interface EnvVar {
  name: string;
  value: string;
}

/** A line of shell with a name, which runs in a worktree. */
export interface Command {
  id: number;
  name: string;
  /** What it is for, in a line; empty for none. */
  description: string;
  line: string;
  /** Where it runs, from the root of the worktree; empty for the root. */
  dir: string;
  /** Read in order before it runs, from the root of the repository. */
  envFiles: string[];
  /** Set after the files. */
  env: EnvVar[];
  /** Whether the overview page has a button for it. */
  isShortcut: boolean;
  /** The names of the triggers that run it. */
  triggers: string[];
  lastRun: Run | null;
}

/** What `PATCH /api/commands/<name>` and `POST /api/commands` take. */
export type CommandFields = Partial<
  Pick<Command, "name" | "description" | "line" | "dir" | "envFiles" | "env" | "isShortcut">
>;

/** One run of a command. */
export interface Run {
  id: number;
  /** The name and the line as they were when it ran. */
  name: string;
  line: string;
  /** The command as it is named now; null once it is deleted. */
  commandName: string | null;
  state: RunState;
  exitCode: number | null;
  origin: RunOrigin;
  /** The name of the trigger when it ran, if it is of one. */
  trigger: string | null;
  branch: string | null;
  commit: string | null;
  proposal: number | null;
  author: Author;
  startedAt: string;
  finishedAt: string | null;
}

export interface RunWithLog extends Run {
  /** The last 1000 lines of its output. */
  log: string;
}

/** A run of the commands of a trigger. */
export interface Job {
  id: number;
  /** The name of the trigger when it ran. */
  trigger: string;
  /** The event it ran on. */
  event: TriggerEvent;
  /** Whether it is on `proposal` and the trigger is required now; false once it is deleted. */
  isRequired: boolean;
  state: JobState;
  proposal: number | null;
  branch: string | null;
  commit: string | null;
  /** Why it stopped before its commands. */
  note: string | null;
  runs: { id: number; name: string; state: RunState; exitCode: number | null }[];
  createdAt: string;
  finishedAt: string | null;
}

/** Commands that run in order when one of its events matches its branch and path patterns. */
export interface Trigger {
  id: number;
  name: string;
  /** One or more, in the order of `TRIGGER_EVENTS`. */
  events: TriggerEvent[];
  /** Patterns of the base branch; empty for all. */
  branches: string[];
  /** Patterns of the changed files; empty for all. */
  paths: string[];
  commands: string[];
  /** Whether the merge settings require it to pass before a merge; read only. */
  isRequired: boolean;
}

/** What `POST /api/triggers` and `PATCH /api/triggers/<name>` take. */
export type TriggerFields = Partial<Omit<Trigger, "id" | "isRequired">>;

export interface Triggers {
  /** In the order they were made. */
  triggers: Trigger[];
  /** The newest job on `merged` into the base branch of each trigger with `merged`. */
  baseJobs: Job[];
  maxCount: number;
}

/** A Markdown text of the project that is edited as a whole: the policy, or a template. */
export interface TextSetting {
  body: string;
  bodyHtml: string;
  /** Changes with the text. */
  revision: string;
}

/** A folder or a file in .localhub/desk/: the files of the project that are not committed. */
export interface DeskEntry {
  name: string;
  kind: "directory" | "file";
  /** 0 for a folder. */
  size: number;
  modifiedAt: string;
}

/** A folder: its folders, then its files. "" is the top one. */
export interface DeskList {
  path: string;
  entries: DeskEntry[];
}

export interface DeskFile {
  path: string;
  size: number;
  modifiedAt: string;
  mediaType: string;
  /** False for an image or other bytes: then the body and the lines are empty. */
  isText: boolean;
  body: string;
  /** Changes with the content; a replacement sends the one it started from. */
  revision: string;
  /** The highlighted lines. */
  lines: string[];
  /** A Markdown file formatted as HTML; null for other files. */
  bodyHtml: string | null;
}

/** A name that has the text (no line), or a line of a text file. */
export interface DeskHit {
  path: string;
  line: number | null;
  text: string | null;
}

/** Something learned, recorded with `lh memory add`. */
export interface Pattern {
  id: string;
  context: string;
  pattern: string;
  /** The day, such as 2026-01-31. */
  addedOn: string;
}
