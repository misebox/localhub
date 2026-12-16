import type { Author, ItemEvent, ReactionKind } from "../src/api/types.ts";
import { REACTIONS } from "../src/item/reactions.ts";
import {
  createItems,
  fakeHash,
  newEvent,
  USER,
  type CommentRecord,
  type ItemRecord,
  type RevisionRecord,
} from "./data.ts";
import { listItems } from "./list.ts";
import { escapeHtml, renderMarkdown } from "./markdown.ts";
import { headCommit, isUnresolved, viewItem, viewSummary } from "./views.ts";

const MAX_FILE_BYTES = 100 * 1024 * 1024;

class RequestError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly details: string[] = [],
  ) {
    super(message);
  }
}

type Body = Record<string, unknown>;

/** What a new reaction takes the place of. */
const REPLACED: Partial<Record<ReactionKind, ReactionKind[]>> = {
  ok: ["not_sure"],
  not_sure: ["ok"],
};

/** The API of docs/design.md over data in memory. */
export function createMockApi({ requireResolved = false } = {}): (
  request: Request,
) => Promise<Response> {
  const items = createItems();
  let revision = 1;
  let nextAttachmentId = 100;

  const findItem = (id: number): ItemRecord => {
    const item = items.find((i) => i.id === id);
    if (!item) throw new RequestError(404, "not_found", `There is no #${id}`);
    return item;
  };

  const findAttachment = (id: number) => {
    for (const item of items) {
      const attachment = item.attachments.find((a) => a.id === id);
      if (attachment) return { item, attachment };
    }
    throw new RequestError(404, "not_found", `There is no attachment ${id}`);
  };

  const saved = (item: ItemRecord, more: object = {}): Response => {
    item.updatedAt = now();
    return changed(item, more);
  };

  const changed = (item: ItemRecord, more: object = {}): Response => {
    revision++;
    return Response.json({ ...viewItem(item, items, requireResolved), ...more });
  };

  function editItem(item: ItemRecord, body: Body): Response {
    checkEditable(item, item.author, item.isDeleted);
    checkRevision(item, null, body);
    const title = requireText(body, "title");
    item.revisions.push(snapshot(item, null));
    item.title = title;
    item.body = typeof body.body === "string" ? body.body : item.body;
    return saved(item);
  }

  function deleteItem(item: ItemRecord): Response {
    checkEditable(item, item.author, item.isDeleted);
    const dependents = items.filter((i) => !i.isDeleted && i.dependsOn.includes(item.id));
    if (dependents.length > 0) {
      const ids = dependents.map((i) => `#${i.id}`);
      const message = `${ids.join(", ")} depends on #${item.id}`;
      throw new RequestError(409, "has_dependents", message, ids);
    }
    item.revisions.push(snapshot(item, null));
    if (item.state !== "merged" && item.state !== "closed") close(item);
    item.isDeleted = true;
    item.events.push(newEvent("deleted", now()));
    return saved(item);
  }

  function changeState(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    if (body.state === item.state || item.state === "merged") throw invalidState(item, body.state);
    if (item.kind === "proposal") return changeProposalState(item, body.state);
    if (body.state === "closed") {
      close(item);
    } else if (body.state === "blocked" && item.state === "open") {
      const reason = requireText(body, "reason");
      item.state = "blocked";
      item.blockedReason = reason;
      item.events.push(newEvent("blocked", now(), { detail: reason }));
    } else if (body.state === "open") {
      item.events.push(newEvent(item.state === "closed" ? "reopened" : "unblocked", now()));
      item.state = "open";
      item.blockedReason = null;
    } else {
      throw invalidState(item, body.state);
    }
    return saved(item);
  }

  function changeProposalState(item: ItemRecord, state: unknown): Response {
    if (state === "closed") {
      close(item);
      return saved(item);
    }
    if (state !== "draft" && state !== "open") throw invalidState(item, state);
    if (state === "open" && item.branch === null) {
      throw new RequestError(409, "invalid_state", `#${item.id} has no branch`);
    }
    const other = items.find(
      (i) => i !== item && i.branch !== null && i.branch === item.branch && isActive(i),
    );
    if (other) {
      const message = `${item.branch} already has #${other.id}`;
      throw new RequestError(409, "branch_has_proposal", message, [`#${other.id}`]);
    }
    const kind = state === "open" ? "readied" : "drafted";
    item.events.push(newEvent(item.state === "closed" ? "reopened" : kind, now()));
    item.state = state;
    return saved(item);
  }

  function judge(item: ItemRecord, body: Body): Response {
    checkCommit(item, body);
    const { verdict } = body;
    if (item.state !== "open") throw invalidState(item, verdict);
    if (verdict !== "approved" && verdict !== "changes_requested") {
      throw new RequestError(400, "invalid_request", "The verdict is unknown");
    }
    if (verdict === "approved") checkResolved(item);
    item.verdict = verdict;
    item.events.push(newEvent(verdict, now(), { commit: headCommit(item) }));
    return saved(item);
  }

  function merge(item: ItemRecord, body: Body): Response {
    checkCommit(item, body);
    if (item.state !== "open") throw invalidState(item, "merged");
    if (item.verdict !== "approved") {
      throw new RequestError(409, "not_approved", `#${item.id} is not approved`);
    }
    checkResolved(item);
    if (item.mergeability !== "mergeable") {
      const message = `#${item.id} has conflicts`;
      throw new RequestError(409, "merge_conflict", message, item.conflictPaths);
    }
    item.state = "merged";
    item.mergeCommit = fakeHash(`merge ${item.id}`);
    item.events.push(newEvent("merged", now(), { commit: headCommit(item) }));
    if (body.keepOpen !== true) closeFinishedIssues(item);
    const isUsed = items.some((i) => i !== item && i.issues.some((id) => item.issues.includes(id)));
    const keptBranchReason =
      body.deleteBranch === true && isUsed ? "it is used in another worktree" : null;
    if (body.deleteBranch === true && !isUsed) {
      item.events.push(newEvent("branch_deleted", now(), { detail: item.branch }));
    }
    return saved(item, { keptBranchReason });
  }

  function closeFinishedIssues(merged: ItemRecord): void {
    for (const issue of items) {
      const isNeeded = items.some((i) => i.state === "open" && i.issues.includes(issue.id));
      if (!merged.issues.includes(issue.id) || isNeeded || issue.state === "closed") continue;
      close(issue);
    }
  }

  function checkResolved(item: ItemRecord): void {
    const unresolved = item.comments.filter(isUnresolved).map((c) => `${item.id}.${c.number}`);
    if (!requireResolved || unresolved.length === 0) return;
    const message = `${unresolved.length} comments are unresolved`;
    throw new RequestError(409, "unresolved_comments", message, unresolved);
  }

  function addComment(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    const text = requireText(body, "body");
    const target = typeof body.parent === "number" ? findComment(item, body.parent) : null;
    item.comments.push({
      number: item.comments.length + 1,
      parent: target && (target.parent ?? target.number),
      category: null,
      body: text,
      commit: headCommit(item),
      position: null,
      isResolved: false,
      author: USER,
      revision: 0,
      isDeleted: false,
      createdAt: now(),
    });
    return saved(item);
  }

  function editComment(item: ItemRecord, comment: CommentRecord, body: Body): Response {
    checkEditable(item, comment.author, comment.isDeleted);
    checkRevision(item, comment, body);
    const text = requireText(body, "body");
    item.revisions.push(snapshot(item, comment));
    comment.body = text;
    comment.revision++;
    return saved(item);
  }

  function deleteComment(item: ItemRecord, comment: CommentRecord): Response {
    checkEditable(item, comment.author, comment.isDeleted);
    item.revisions.push(snapshot(item, comment));
    comment.isDeleted = true;
    item.events.push(newEvent("deleted", now(), { comment: comment.number }));
    return saved(item);
  }

  function resolveComment(item: ItemRecord, comment: CommentRecord, body: Body): Response {
    checkNotDeleted(item);
    if (comment.parent !== null || typeof body.resolved !== "boolean") {
      throw new RequestError(400, "invalid_request", "Only a whole thread can be resolved");
    }
    comment.isResolved = body.resolved;
    const kind = body.resolved ? "resolved" : "unresolved";
    const about = { comment: comment.number, commit: headCommit(item) };
    item.events.push(newEvent(kind, now(), about));
    return saved(item);
  }

  function react(
    item: ItemRecord,
    comment: CommentRecord | null,
    name: string | undefined,
    isOn: boolean,
  ): Response {
    checkNotDeleted(item);
    if (comment?.isDeleted) throw new RequestError(409, "invalid_state", "It is deleted");
    const kind = REACTIONS.find((reaction) => reaction.kind === name)?.kind;
    if (!kind) throw new RequestError(400, "invalid_request", `There is no reaction ${name}`);
    const target = comment?.number ?? null;
    const removed = [kind, ...(isOn ? (REPLACED[kind] ?? []) : [])];
    item.reactions = item.reactions.filter(
      (r) => r.comment !== target || !isUser(r.author) || !removed.includes(r.kind),
    );
    if (isOn) item.reactions.push({ comment: target, kind, author: USER });
    return changed(item);
  }

  async function attach(item: ItemRecord, url: URL, request: Request): Promise<Response> {
    checkNotDeleted(item);
    const content = new Uint8Array(await request.arrayBuffer());
    if (content.length > MAX_FILE_BYTES) {
      throw new RequestError(413, "file_too_large", "A file can be 100 MB at most");
    }
    item.attachments.push({
      id: nextAttachmentId++,
      name: url.searchParams.get("name") ?? "file",
      mediaType: request.headers.get("Content-Type") ?? "application/octet-stream",
      size: content.length,
      author: USER,
      content,
    });
    return saved(item);
  }

  function detach(id: number): Response {
    const { item, attachment } = findAttachment(id);
    checkAuthor(attachment.author);
    item.attachments = item.attachments.filter((a) => a.id !== id);
    return saved(item);
  }

  function previewAttachment(id: number): Response {
    const { attachment } = findAttachment(id);
    const source = new TextDecoder().decode(attachment.content);
    const isMarkdown = attachment.mediaType === "text/markdown";
    return Response.json({
      sourceHtml: escapeHtml(source),
      bodyHtml: isMarkdown ? renderMarkdown(source) : null,
    });
  }

  function sendFile(id: number, url: URL): Response {
    const { attachment } = findAttachment(id);
    const headers = new Headers({
      "Content-Type": attachment.mediaType,
      "X-Content-Type-Options": "nosniff",
    });
    if (attachment.mediaType !== "application/pdf") {
      headers.set("Content-Security-Policy", "sandbox");
    }
    if (url.searchParams.has("download")) headers.set("Content-Disposition", "attachment");
    return new Response(attachment.content, { headers });
  }

  async function route(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const [root, resource, id, part, number, action, detail] = url.pathname.split("/").slice(1);
    if (root === "files" && request.method === "GET") return sendFile(Number(resource), url);

    switch (`${request.method} ${resource}`) {
      case "GET repository":
        return Response.json({
          name: "example",
          userName: USER.name,
          settings: { baseBranch: "main", requireResolved, deleteBranchOnMerge: true },
        });
      case "GET revision":
        return Response.json({ revision: String(revision) });
      case "GET attachments":
        return previewAttachment(Number(id));
      case "DELETE attachments":
        return detach(Number(id));
    }
    if (resource === "proposals" && request.method === "POST") {
      const item = findItem(Number(id));
      checkNotDeleted(item);
      const body = (await request.json()) as Body;
      if (part === "verdicts") return judge(item, body);
      if (part === "merge") return merge(item, body);
    }
    if (resource !== "items") throw noSuchPage(url);
    if (!id) {
      const summaries = items.filter((i) => !i.isDeleted).map((i) => viewSummary(i, items));
      return Response.json(listItems(summaries, url.searchParams));
    }

    const item = findItem(Number(id));
    if (request.method === "POST" && part === "attachments") return attach(item, url, request);
    const readBody = async () => (await request.json()) as Body;
    const name = [request.method, part, number && ":number", action, detail && ":kind"]
      .filter(Boolean)
      .join(" ");
    switch (name) {
      case "GET":
        return Response.json(viewItem(item, items, requireResolved));
      case "PATCH":
        return editItem(item, await readBody());
      case "DELETE":
        return deleteItem(item);
      case "PUT state":
        return changeState(item, await readBody());
      case "PUT reactions :number":
      case "DELETE reactions :number":
        return react(item, null, number, request.method === "PUT");
      case "PUT comments :number reactions :kind":
      case "DELETE comments :number reactions :kind":
        return react(item, findComment(item, Number(number)), detail, request.method === "PUT");
      case "GET revisions":
        return Response.json({ revisions: listRevisions(item, url.searchParams.get("comment")) });
      case "POST comments":
        return addComment(item, await readBody());
      case "PATCH comments :number":
        return editComment(item, findComment(item, Number(number)), await readBody());
      case "DELETE comments :number":
        return deleteComment(item, findComment(item, Number(number)));
      case "PUT comments :number resolved":
        return resolveComment(item, findComment(item, Number(number)), await readBody());
    }
    throw noSuchPage(url);
  }

  return async (request) => {
    try {
      return await route(request);
    } catch (error) {
      if (!(error instanceof RequestError)) throw error;
      const { code, message, details } = error;
      return Response.json({ error: { code, message, details } }, { status: error.status });
    }
  };
}

function close(item: ItemRecord): void {
  item.events.push(newEvent("closed", now(), { detail: item.state }));
  item.state = "closed";
  item.blockedReason = null;
}

function isActive(item: ItemRecord): boolean {
  return item.state === "draft" || item.state === "open";
}

function checkCommit(item: ItemRecord, body: Body): void {
  if (body.commit !== headCommit(item)) {
    throw new RequestError(409, "stale_commit", `${item.branch} has newer commits`);
  }
}

function findComment(item: ItemRecord, number: number): CommentRecord {
  const comment = item.comments.find((c) => c.number === number);
  if (!comment) throw new RequestError(404, "not_found", `There is no #${item.id}.${number}`);
  return comment;
}

function listRevisions(
  item: ItemRecord,
  comment: string | null,
): Omit<RevisionRecord, "comment">[] {
  const number = comment === null ? null : Number(comment);
  return item.revisions
    .filter((r) => r.comment === number)
    .map(({ title, body, replacedAt }) => ({ title, body, replacedAt }));
}

function snapshot(item: ItemRecord, comment: CommentRecord | null): RevisionRecord {
  if (comment) {
    return { comment: comment.number, title: null, body: comment.body, replacedAt: now() };
  }
  return { comment: null, title: item.title, body: item.body, replacedAt: now() };
}

function checkRevision(item: ItemRecord, comment: CommentRecord | null, body: Body): void {
  const current =
    comment?.revision ?? item.revisions.filter((revision) => revision.comment === null).length;
  if (body.revision !== current) {
    throw new RequestError(409, "edit_conflict", "The text was changed after you opened it");
  }
}

function checkEditable(item: ItemRecord, author: Author, isDeleted: boolean): void {
  checkNotDeleted(item);
  if (isDeleted) throw new RequestError(409, "invalid_state", "It is deleted");
  checkAuthor(author);
}

function checkNotDeleted(item: ItemRecord): void {
  if (item.isDeleted) throw new RequestError(409, "invalid_state", `#${item.id} is deleted`);
}

function checkAuthor(author: Author): void {
  if (!isUser(author)) {
    throw new RequestError(403, "not_author", `Only ${author.name} can change it`);
  }
}

function isUser(author: Author): boolean {
  return author.kind === USER.kind && author.name === USER.name;
}

function requireText(body: Body, key: string): string {
  const text = body[key];
  if (typeof text === "string" && text.trim() !== "") return text;
  throw new RequestError(400, "invalid_request", `The ${key} is empty`);
}

function invalidState(item: ItemRecord, state: unknown): RequestError {
  return new RequestError(
    409,
    "invalid_state",
    `#${item.id} cannot go from ${item.state} to ${state}`,
  );
}

function noSuchPage(url: URL): RequestError {
  return new RequestError(404, "not_found", `No such page: ${url.pathname}`);
}

function now(): ItemEvent["createdAt"] {
  return new Date().toISOString().replace(/\.\d+Z$/, "Z");
}
