import type {
  Comment,
  CommentPosition,
  IssueSummary,
  Item,
  ItemKind,
  ItemMark,
  ItemRef,
  ProposalSummary,
  Reaction,
} from "../src/api/types.ts";
import { REACTIONS } from "../src/item/reactions.ts";
import { sortLabels } from "./labels.ts";
import type { CommentRecord, ItemRecord } from "./data.ts";
import { highlight } from "./highlight.ts";
import { renderMarkdown } from "./markdown.ts";
import type { Repository } from "./repository.ts";
import { splitLines } from "./textDiff.ts";

const EXCERPT_LINES = 3;

export function viewSummary(
  item: ItemRecord,
  all: readonly ItemRecord[],
): IssueSummary | ProposalSummary {
  const base = {
    id: item.id,
    title: item.title,
    commentCount: item.comments.filter((comment) => !comment.isDeleted).length,
    unresolvedCount: item.comments.filter(isUnresolved).length,
    createdAt: item.createdAt,
    updatedAt: item.updatedAt,
  };
  if (item.kind === "issue") {
    return {
      ...base,
      kind: "issue",
      state: item.state,
      blockedReason: item.blockedReason,
      blockedBy: blockersOf(item, all),
      issueType: item.issueType,
      parentId: item.parent,
      labels: sortLabels(item.labels).map(({ name, color }) => ({ name, color })),
      branches: item.branches,
      dependsOn: item.dependsOn,
      waitsFor: item.dependsOn.filter((id) => all.find((i) => i.id === id)?.state !== "closed"),
    };
  }
  return {
    ...base,
    kind: "proposal",
    state: item.state,
    isDraft: item.isDraft,
    isMerged: isMerged(item),
    publishedUrl: item.publishedUrl,
    branch: item.branch,
    issues: item.issues,
    verdict: item.verdict,
    mergeability: item.mergeability,
  };
}

export function viewItem(
  item: ItemRecord,
  all: readonly ItemRecord[],
  repository: Repository,
  requireResolved: boolean,
): Item {
  const refs = (isIncluded: (other: ItemRecord) => boolean): ItemRef[] =>
    all
      .filter((other) => !other.isDeleted && isIncluded(other))
      .map((other) => viewRef(other, all));
  const kindOf = (id: number) => all.find((other) => other.id === id)?.kind;
  const base = {
    id: item.id,
    title: item.title,
    body: item.isDeleted ? null : item.body,
    bodyHtml: item.isDeleted ? null : renderMarkdown(item.body, kindOf),
    reactions: viewReactions(item, null),
    comments: item.comments.map((comment) => viewComment(item, comment, repository, kindOf)),
    events: item.events,
    attachments: item.attachments.map(({ id, name, mediaType, size, author }) => ({
      id,
      name,
      mediaType,
      size,
      author,
      url: `/files/${id}/${encodeURIComponent(name)}`,
    })),
    author: item.author,
    revision: item.revisions.filter((r) => r.comment === null).length,
    isDeleted: item.isDeleted,
    createdAt: item.createdAt,
    updatedAt: item.updatedAt,
  };
  if (item.kind === "issue") {
    return {
      ...base,
      kind: "issue",
      state: item.state,
      issueType: item.issueType,
      labels: sortLabels(item.labels).map(({ name, color }) => ({ name, color })),
      blockedReason: item.blockedReason,
      blockedBy: blockersOf(item, all),
      branches: item.branches.map((name) => ({ name, baseBranch: "main" })),
      proposals: refs((other) => other.issues.includes(item.id)),
      dependsOn: refs((other) => item.dependsOn.includes(other.id)),
      dependents: refs((other) => other.dependsOn.includes(item.id)),
      related: refs((other) => item.related.includes(other.id) || other.related.includes(item.id)),
      parent: refs((other) => other.id === item.parent)[0] ?? null,
      subIssues: refs((other) => other.parent === item.id),
    };
  }
  return {
    ...base,
    kind: "proposal",
    state: item.state,
    isDraft: item.isDraft,
    isMerged: isMerged(item),
    publishedUrl: item.publishedUrl,
    branch: item.branch,
    baseBranch: item.baseBranch,
    headCommit: headCommit(item),
    mergeCommit: item.mergeCommit,
    issues: refs((other) => item.issues.includes(other.id)),
    commits: item.commits,
    verdict: item.verdict,
    approveBlockers:
      requireResolved && item.comments.some(isUnresolved) ? ["unresolved_comments"] : [],
    mergeability: { status: item.mergeability, paths: item.conflictPaths },
    // The API of the mock sets these from its repository and commands.
    isBehindBase: false,
    mergeBlockers: [],
    jobs: [],
  };
}

export function isMerged(item: ItemRecord): boolean {
  return item.mergeCommit !== null;
}

/** The mark of the item itself, without what it waits for. */
export function markOf(item: ItemRecord): ItemMark | null {
  if (item.blockedReason !== null) return "blocked";
  if (item.isDraft) return "draft";
  if (isMerged(item)) return "merged";
  return item.publishedUrl === null ? null : "published";
}

/** The blocked issues that an open issue waits for, directly or through other open ones. */
function blockersOf(item: ItemRecord, all: readonly ItemRecord[]): number[] {
  const found = new Set<number>();
  const visit = ({ state, dependsOn }: ItemRecord): void => {
    if (state === "closed") return;
    for (const other of all.filter(({ id }) => dependsOn.includes(id))) {
      if (other.blockedReason !== null) found.add(other.id);
      visit(other);
    }
  };
  visit(item);
  return [...found].toSorted((a, b) => a - b);
}

export function viewRef(item: ItemRecord, all: readonly ItemRecord[]): ItemRef {
  const mark = blockersOf(item, all).length > 0 ? "blocked" : markOf(item);
  return { id: item.id, title: item.title, state: item.state, mark };
}

export function headCommit(item: ItemRecord): string | null {
  return item.commits.at(-1)?.hash ?? null;
}

function viewComment(
  item: ItemRecord,
  comment: CommentRecord,
  repository: Repository,
  kindOf: (id: number) => ItemKind | undefined,
): Comment {
  const reactions = viewReactions(item, comment.number);
  const position = viewPosition(item, comment, repository);
  if (comment.isDeleted) return { ...comment, position, reactions, body: null, bodyHtml: null };
  return { ...comment, position, reactions, bodyHtml: renderMarkdown(comment.body, kindOf) };
}

function viewPosition(
  item: ItemRecord,
  { commit, position }: CommentRecord,
  repository: Repository,
): CommentPosition | null {
  const made = repository.find(commit ?? "");
  const head = repository.find(headCommit(item) ?? "");
  if (!position || !made || !head) return null;
  const { path, line } = position;
  const current = repository.followLine(made, head, position);
  const first = Math.max(0, line - EXCERPT_LINES);
  return {
    path,
    line,
    currentPath: current?.path ?? null,
    currentLine: current?.line ?? null,
    isOutdated: current === null,
    excerpt: splitLines(made.files.get(path) ?? "")
      .slice(first, line)
      .map((text, i) => ({ number: first + i + 1, html: highlight(text) })),
  };
}

function viewReactions(item: ItemRecord, comment: number | null): Reaction[] {
  return REACTIONS.map(({ kind }) => ({
    kind,
    authors: item.reactions
      .filter((reaction) => reaction.comment === comment && reaction.kind === kind)
      .map((reaction) => reaction.author),
  })).filter(({ authors }) => authors.length > 0);
}

export function isUnresolved(comment: CommentRecord): boolean {
  return comment.parent === null && !comment.isResolved && !comment.isDeleted;
}
