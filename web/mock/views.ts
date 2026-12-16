import type {
  Comment,
  IssueState,
  IssueSummary,
  Item,
  ItemRef,
  ProposalState,
  ProposalSummary,
  Reaction,
} from "../src/api/types.ts";
import { REACTIONS } from "../src/item/reactions.ts";
import type { CommentRecord, ItemRecord } from "./data.ts";
import { renderMarkdown } from "./markdown.ts";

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
      state: item.state as IssueState,
      branches: item.branches,
      waitsFor: item.dependsOn.filter((id) => all.find((i) => i.id === id)?.state !== "closed"),
    };
  }
  return {
    ...base,
    kind: "proposal",
    state: item.state as ProposalState,
    branch: item.branch,
    issues: item.issues,
    verdict: item.verdict,
    mergeability: item.mergeability,
  };
}

export function viewItem(
  item: ItemRecord,
  all: readonly ItemRecord[],
  requireResolved: boolean,
): Item {
  const refs = (isIncluded: (other: ItemRecord) => boolean): ItemRef[] =>
    all
      .filter((other) => !other.isDeleted && isIncluded(other))
      .map(({ id, title, state }) => ({ id, title, state }));
  const base = {
    id: item.id,
    title: item.title,
    body: item.isDeleted ? null : item.body,
    bodyHtml: item.isDeleted ? null : renderMarkdown(item.body),
    reactions: viewReactions(item, null),
    comments: item.comments.map((comment) => viewComment(item, comment)),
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
      state: item.state as IssueState,
      blockedReason: item.blockedReason,
      branches: item.branches.map((name) => ({ name, baseBranch: "main" })),
      proposals: refs((other) => other.issues.includes(item.id)),
      dependsOn: refs((other) => item.dependsOn.includes(other.id)),
      dependents: refs((other) => other.dependsOn.includes(item.id)),
    };
  }
  return {
    ...base,
    kind: "proposal",
    state: item.state as ProposalState,
    branch: item.branch,
    baseBranch: "main",
    headCommit: headCommit(item),
    mergeCommit: item.mergeCommit,
    issues: refs((other) => item.issues.includes(other.id)),
    commits: item.commits,
    verdict: item.verdict,
    approveBlockers:
      requireResolved && item.comments.some(isUnresolved) ? ["unresolved_comments"] : [],
    mergeability: { status: item.mergeability, paths: item.conflictPaths },
  };
}

export function headCommit(item: ItemRecord): string | null {
  return item.commits.at(-1)?.hash ?? null;
}

function viewComment(item: ItemRecord, comment: CommentRecord): Comment {
  const reactions = viewReactions(item, comment.number);
  if (comment.isDeleted) return { ...comment, reactions, body: null, bodyHtml: null };
  return { ...comment, reactions, bodyHtml: renderMarkdown(comment.body) };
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
