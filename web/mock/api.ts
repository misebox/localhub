import type {
  Author,
  Branch,
  BranchCommits,
  BranchUpdate,
  CommandFields,
  Commit,
  CommitDetail,
  ConflictResolution,
  EnvVar,
  FileContent,
  IssueType,
  ItemEvent,
  ItemKind,
  Proposal,
  ProposalDiff,
  RemoteBranches,
  Repository as RepositoryView,
  TextSetting,
  Tree,
  TriggerEvent,
  TriggerFields,
} from "../src/api/types.ts";
import { ISSUE_TYPES } from "../src/api/types.ts";
import { Commands, type Occasion } from "./commands.ts";
import { foldFiles } from "./diffLimits.ts";
import { RequestError } from "./errors.ts";
import { findAgentRequest } from "../src/item/agentRequest.ts";
import { REACTIONS } from "../src/item/reactions.ts";
import {
  createItems,
  fakeHash,
  newEvent,
  newRecord,
  PATTERNS,
  PROPOSAL_TEMPLATE,
  USER,
  type CommentRecord,
  type ItemRecord,
  type RevisionRecord,
} from "./data.ts";
import { cleanName, Labels, sameName } from "./labels.ts";
import { listItems } from "./list.ts";
import { escapeHtml, renderMarkdown } from "./markdown.ts";
import { Memory } from "./memory.ts";
import { Desk, mediaTypeOf } from "./desk.ts";
import { BASE_BRANCH, isBinary, Repository, toCommit, type CommitRecord } from "./repository.ts";
import { splitLines } from "./textDiff.ts";
import { highlight } from "./highlight.ts";
import {
  headCommit,
  isMerged,
  isUnresolved,
  markOf,
  viewItem,
  viewRef,
  viewSummary,
} from "./views.ts";

const COMMITS_PER_PAGE = 50;
const MAX_FILE_BYTES = 100 * 1024 * 1024;

type Body = Record<string, unknown>;

/** The kind of item under "/api/issues" and "/api/proposals". */
const KINDS: ReadonlyMap<string, ItemKind> = new Map([
  ["issues", "issue"],
  ["proposals", "proposal"],
]);

/** The branches of the remote "origin", as if it was fetched. */
const REMOTE_BRANCHES: RemoteBranches = { remote: "origin", branches: [BASE_BRANCH, "release"] };

/** The API of one project over data in memory, at "/api/..." and "/files/...". */
export function createMockApi(
  options: { requireResolved?: boolean; clock?: () => number; name?: string } = {},
): (request: Request) => Promise<Response> {
  let { requireResolved = false } = options;
  let [projectName, baseBranch, deleteBranchOnMerge] = [options.name ?? "example", "", true];
  let policy = "- Write the tests with the change\n- Keep the dependencies few\n";
  let proposalTemplate = PROPOSAL_TEMPLATE;
  const items = createItems();
  const repository = new Repository(items);
  const labels = new Labels(items);
  const memory = new Memory(PATTERNS);
  const desk = new Desk(now());
  checkConflicts();
  const commands = new Commands(options.clock ?? Date.now);
  seedCommands();
  let revision = 1;
  let nextAttachmentId = 100;

  const findItem = (id: number): ItemRecord => {
    const item = items.find((i) => i.id === id);
    if (!item) throw new RequestError(404, "not_found", `There is no #${id}`);
    return item;
  };
  /** The other kind is not found, as in the real API. */
  const findItemOf = (kind: ItemKind, id: number): ItemRecord => {
    const item = findItem(id);
    if (item.kind === kind) return item;
    const names = { issue: "an issue", proposal: "a proposal" };
    const message = `#${id} is ${names[item.kind]}, not ${names[kind]}`;
    throw new RequestError(404, "not_found", message);
  };
  const kindOf = (id: number) => items.find((i) => i.id === id)?.kind;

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
    return Response.json({ ...view(item), ...more });
  };

  const view = (item: ItemRecord) => {
    const found = viewItem(item, items, repository, requireResolved);
    if (found.kind !== "proposal") return found;
    return {
      ...found,
      isBehindBase: isBehindBase(item),
      mergeBlockers: listMergeBlockers(item),
      jobs: commands.jobsOf(item.id),
    };
  };

  function isBehindBase(item: ItemRecord): boolean {
    const hash = headCommit(item);
    const head = hash === null ? null : repository.find(hash);
    if (!isOpen(item) || !head) return false;
    const base = repository.head(item.baseBranch);
    return repository.mergeBase(head, base).hash !== base.hash;
  }

  /** What a merge needs besides a branch without conflicts. Each throws if it is not met. */
  const mergeConditions: readonly ((item: ItemRecord) => void)[] = [
    (item) => {
      if (item.verdict === "approved") return;
      const message = `#${item.id} is not approved at its newest commit`;
      throw new RequestError(409, "not_approved", message);
    },
    checkResolved,
    (item) => {
      const check = occasionOf(item, "proposal");
      if (check) commands.checkRequired(check);
    },
  ];

  function listMergeBlockers(item: ItemRecord): Proposal["mergeBlockers"] {
    if (item.isDeleted || !isReady(item) || headCommit(item) === null) return [];
    return mergeConditions.flatMap((check) => {
      try {
        check(item);
        return [];
      } catch (error) {
        if (!(error instanceof RequestError)) throw error;
        return [{ code: error.code, message: error.message }];
      }
    });
  }

  /** An event of a proposal on its newest commit, or on `commit`; null without commits. */
  function occasionOf(item: ItemRecord, event: TriggerEvent, commit?: string): Occasion | null {
    const head = headCommit(item);
    if (head === null) return null;
    const files = viewDiff(item, new URLSearchParams()).files;
    return {
      event,
      proposal: item.id,
      branch: item.branch ?? "",
      target: item.baseBranch,
      commit: commit ?? head,
      changed: files.flatMap((file) => (file.oldPath ? [file.oldPath, file.path] : [file.path])),
    };
  }

  function startTriggers(item: ItemRecord, event: TriggerEvent, commit?: string): void {
    const occasion = occasionOf(item, event, commit);
    if (occasion) commands.startTriggers(occasion, event === "proposal");
  }

  /** Starts all the triggers on proposal that match, also those that ran on the newest commit. */
  function startAgain(item: ItemRecord): void {
    const occasion = occasionOf(item, "proposal");
    if (occasion) commands.startTriggers(occasion, false);
  }

  function startCheck(item: ItemRecord): Response {
    checkNotDeleted(item);
    if (!isOpen(item)) throw invalidState(item, "it is closed");
    const occasion = occasionOf(item, "proposal");
    if (occasion === null || item.branch === null) {
      throw new RequestError(409, "invalid_state", `#${item.id} has no branch`);
    }
    if (commands.startTriggers(occasion, false).length === 0) {
      const message = `no trigger on proposal matches #${item.id}`;
      throw new RequestError(409, "invalid_state", message);
    }
    return changed(item);
  }

  function add(item: ItemRecord): Response {
    items.push(item);
    checkConflicts();
    return changed(item);
  }

  const nextId = () => Math.max(...items.map((item) => item.id)) + 1;

  /** Commands and triggers as a project has them, with the triggers run on the active proposals. */
  function seedCommands(): void {
    commands.create({
      name: "test",
      description: "Run the unit tests",
      line: "bun test",
      isShortcut: true,
    });
    commands.create({ name: "lint", line: "bun run lint", dir: "web", isShortcut: true });
    commands.create({
      name: "build",
      line: "bun run build",
      envFiles: [".env.example"],
      env: [{ name: "NODE_ENV", value: "production" }],
    });
    commands.createTrigger({ name: "check", events: ["proposal"], commands: ["test", "lint"] });
    commands.createTrigger({
      name: "web",
      events: ["proposal", "approved"],
      paths: ["web/**", "!web/**/*.md"],
      commands: ["lint"],
    });
    commands.createTrigger({
      name: "build",
      events: ["merged"],
      branches: [BASE_BRANCH],
      commands: ["build"],
    });
    const hourAgo = new Date(Date.now() - 3_600_000).toISOString().replace(/\.\d+Z$/, "Z");
    for (const item of items.filter(isOpen)) {
      const occasion = item.branch === null ? null : occasionOf(item, "proposal");
      if (occasion) commands.startTriggers(occasion, false, hourAgo);
    }
  }

  function createIssue(body: Body): Response {
    const draft = {
      ...readNew(body),
      issueType: readIssueType(body.issueType),
      dependsOn: readIssueIds(body.dependsOn),
      related: readIssueIds(body.related),
    };
    const item = newRecord(nextId(), "issue", requireText(body, "title"), draft);
    addLabels(item, readNames(body.labels));
    return add(item);
  }

  /** Adds those it does not have, with an event for each. */
  function addLabels(item: ItemRecord, names: readonly string[]): void {
    for (const name of names) {
      const label = labels.findOrCreate(name);
      if (item.labels.includes(label)) continue;
      item.labels.push(label);
      item.events.push(newEvent("labeled", now(), { detail: label.name }));
    }
  }

  function setLabels(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    const names = readNames(body.labels);
    const kept = item.labels.filter((label) => names.some((name) => sameName(name, label.name)));
    for (const label of item.labels.filter((one) => !kept.includes(one))) {
      item.events.push(newEvent("unlabeled", now(), { detail: label.name }));
    }
    item.labels = kept;
    addLabels(item, names);
    return saved(item);
  }

  function changeLabels(method: string, url: URL, body: Body): Response {
    const name = url.searchParams.get("name") ?? "";
    if (method === "DELETE") labels.delete(name);
    else labels.change(name, body);
    return changes(labels.list());
  }

  function createProposal(body: Body): Response {
    const branch = typeof body.branch === "string" ? body.branch : null;
    if (branch === null && body.isDraft !== true) {
      const message = "a proposal without a branch must be a draft";
      throw new RequestError(400, "invalid_request", message);
    }
    const other = items.find((i) => branch !== null && i.branch === branch && isOpen(i));
    if (other) {
      throw new RequestError(409, "branch_has_proposal", `${branch} already has #${other.id}`);
    }
    const owner = items.find((i) => i.kind === "issue" && i.branches.includes(branch ?? ""));
    const issues = body.issues ? readIssueIds(body.issues) : owner ? [owner.id] : [];
    const commits = branch === null ? [] : viewNewCommits(branch);
    const title = body.title ?? items.find((i) => i.id === issues[0])?.title;
    const item = newRecord(
      nextId(),
      "proposal",
      requireText({ title: title ?? commits[0]?.subject }, "title"),
      {
        ...readNew(body),
        isDraft: body.isDraft === true,
        branch,
        issues,
        commits,
      },
    );
    items.push(item);
    checkConflicts();
    if (branch !== null) startTriggers(item, "proposal");
    return changed(item);
  }

  /** The commits that only the branch has, oldest first. */
  function viewNewCommits(branch: string, into = BASE_BRANCH): Commit[] {
    const base = new Set(repository.log(repository.head(into)));
    const commits = repository.log(findCommit(branch)).filter((commit) => !base.has(commit));
    return commits.map(toCommit).toReversed();
  }

  function readIssueIds(ids: unknown): number[] {
    const issues = (Array.isArray(ids) ? ids : []).map((id) => findItem(Number(id)));
    const other = issues.find((item) => item.kind !== "issue");
    if (other) throw new RequestError(400, "invalid_request", `#${other.id} is not an issue`);
    return issues.map((issue) => issue.id);
  }

  function viewProject(): RepositoryView {
    return {
      name: projectName,
      userName: USER.name,
      settings: {
        baseBranch: baseBranch === "" ? BASE_BRANCH : baseBranch,
        isBaseBranchSet: baseBranch !== "",
        requireResolved,
        deleteBranchOnMerge,
        requiredTriggers: commands.requiredNames(),
      },
    };
  }

  function changeSettings(body: Body): Response {
    if (typeof body.baseBranch === "string") {
      if (body.baseBranch !== "" && !repository.branches.has(body.baseBranch)) {
        const message = `branch ${body.baseBranch} does not exist`;
        throw new RequestError(400, "invalid_request", message);
      }
    }
    if (Array.isArray(body.requiredTriggers)) commands.require(body.requiredTriggers.map(String));
    if (typeof body.baseBranch === "string") baseBranch = body.baseBranch;
    if (typeof body.name === "string") projectName = body.name;
    if (typeof body.requireResolved === "boolean") requireResolved = body.requireResolved;
    if (typeof body.deleteBranchOnMerge === "boolean") {
      deleteBranchOnMerge = body.deleteBranchOnMerge;
    }
    revision++;
    return Response.json(viewProject());
  }

  function listBranches(): Branch[] {
    return [...repository.branches.keys()].map((name) => {
      const issue = items.find((i) => i.kind === "issue" && i.branches.includes(name));
      const proposals = items
        .filter((i) => i.kind === "proposal" && i.branch === name)
        .toReversed();
      const linked = proposals.flatMap((proposal) => proposal.issues).map(findItem);
      const issues = [...new Set([...(issue ? [issue] : []), ...linked])];
      return {
        name,
        baseBranch: BASE_BRANCH,
        issue: issue ? viewRef(issue, items) : null,
        proposal: proposals.find(isOpen)?.id ?? null,
        lastCommit: toCommit(repository.head(name)),
        proposals: proposals.map((proposal) => viewRef(proposal, items)),
        issues: issues.map((other) => viewRef(other, items)),
        isBase: name === BASE_BRANCH,
        deleteBlocker: deleteBlocker(name),
      };
    });
  }

  /** Why a branch cannot be deleted, or null; as `DELETE /api/branches` decides it. */
  function deleteBlocker(name: string): string | null {
    if (name === BASE_BRANCH) return "it is the base branch";
    const proposals = items.filter((i) => i.kind === "proposal" && i.branch === name);
    const active = proposals.find(isOpen);
    if (active) return `#${active.id} is open on it`;
    const head = repository.head(name);
    if (proposals.some((p) => isMerged(p) && headCommit(p) === head.hash)) return null;
    if (!repository.log(repository.head(BASE_BRANCH)).includes(head)) {
      return "it has commits that are not merged";
    }
    const issue = items.find((i) => i.kind === "issue" && i.branches.includes(name));
    return issue && issue.state !== "closed" ? `#${issue.id} is not closed` : null;
  }

  /** As the server checks it, but a name only needs to have no spaces. */
  function createBranch(body: Body): Response {
    const name = String(body.name ?? "");
    const from = typeof body.from === "string" ? body.from : BASE_BRANCH;
    if (name === "" || /\s/.test(name)) {
      throw new RequestError(400, "invalid_request", `${name} is not a valid branch name`);
    }
    if (repository.branches.has(name)) {
      throw new RequestError(400, "invalid_request", `there is a branch ${name} already`);
    }
    const start = repository.branches.get(from);
    if (start === undefined) throw new RequestError(404, "not_found", `there is no branch ${from}`);
    repository.branches.set(name, start);
    return changes({ branches: listBranches() });
  }

  function deleteBranch(name: string): Response {
    if (!repository.branches.has(name)) {
      throw new RequestError(404, "not_found", `there is no branch ${name}`);
    }
    const blocker = deleteBlocker(name);
    if (blocker) throw new RequestError(409, "invalid_state", `cannot delete ${name}: ${blocker}`);
    repository.branches.delete(name);
    revision++;
    return Response.json({ branches: listBranches() });
  }

  function changes(response: object): Response {
    revision++;
    return Response.json(response);
  }

  async function answerCommands(request: Request, parts: string[]): Promise<Response | null> {
    const [resource, name = "", part] = parts.map(decodeURIComponent);
    const readBody = async () => (await request.json()) as Body;
    switch (`${request.method} ${resource}${name ? " :name" : ""}${part ? ` ${part}` : ""}`) {
      case "GET commands":
        return Response.json({ commands: commands.list() });
      case "POST commands":
        return changes(commands.create(readFields(await readBody())));
      case "GET commands :name": {
        const command = commands.find(name);
        return Response.json({ command: commands.view(command), runs: commands.runsOf(command) });
      }
      case "PATCH commands :name":
        return changes(commands.edit(name, readFields(await readBody())));
      case "DELETE commands :name":
        commands.delete(name);
        return changes({ commands: commands.list() });
      case "POST commands :name runs": {
        const command = commands.find(name);
        const body = await readBody();
        const branch = typeof body.branch === "string" ? body.branch : BASE_BRANCH;
        const origin =
          typeof body.branch === "string" ? ("branch" as const) : ("shortcut" as const);
        const commit = findCommit(branch).hash;
        return changes(commands.start(command, { origin, branch, commit, proposal: null }));
      }
      case "GET runs :name":
        return Response.json(commands.viewRunWithLog(Number(name)));
      case "POST runs :name cancel":
        return changes(commands.cancel(Number(name)));
      case "GET triggers":
        return Response.json(commands.viewTriggers(BASE_BRANCH));
      case "POST triggers":
        commands.createTrigger(readTriggerFields(await readBody()));
        return changes(commands.viewTriggers(BASE_BRANCH));
      case "PATCH triggers :name":
        commands.editTrigger(name, readTriggerFields(await readBody()));
        return changes(commands.viewTriggers(BASE_BRANCH));
      case "DELETE triggers :name":
        commands.deleteTrigger(name);
        return changes(commands.viewTriggers(BASE_BRANCH));
      case "POST branches":
        return createBranch(await readBody());
      case "DELETE branches": {
        const url = new URL(request.url);
        return deleteBranch(url.searchParams.get("name") ?? "");
      }
    }
    return null;
  }

  /** `/api/desk...`: the path is in the query, except for a move. */
  async function answerDesk(request: Request, url: URL, part: string | undefined) {
    const path = url.searchParams.get("path") ?? "";
    switch (`${request.method} ${part ?? ""}`) {
      case "GET ":
        return Response.json(desk.list(path));
      case "GET file":
        return Response.json(desk.view(path));
      case "GET raw":
        return desk.raw(path);
      case "GET search":
        return Response.json(desk.search(url.searchParams.get("q") ?? ""));
      case "PUT file": {
        const body = (await request.json()) as Body;
        const seen = typeof body.revision === "string" ? body.revision : null;
        desk.write(path, String(body.body ?? ""), seen, now());
        return changes(desk.view(path));
      }
      case "POST folder":
        desk.makeFolder(path);
        return changes({ path });
      case "POST move": {
        const body = (await request.json()) as Body;
        desk.move(String(body.from ?? ""), String(body.to ?? ""));
        return changes({ path: body.to });
      }
      case "DELETE ":
        desk.delete(path, url.searchParams.has("recursive"));
        return changes({ path });
    }
    throw noSuchPage(url);
  }

  /** The text that replaces `text`. `what`: such as "policy". */
  function replaceText(text: string, body: Body, what: string): string {
    if (body.revision !== fakeHash(text)) {
      throw new RequestError(409, "edit_conflict", `the ${what} was changed after you opened it`);
    }
    revision++;
    return typeof body.body === "string" ? body.body : text;
  }

  function changePolicy(body: Body): Response {
    policy = replaceText(policy, body, "policy");
    return Response.json(viewText(policy));
  }

  function changeProposalTemplate(body: Body): Response {
    proposalTemplate = replaceText(proposalTemplate, body, "template");
    return Response.json(viewText(proposalTemplate));
  }

  function editItem(item: ItemRecord, body: Body): Response {
    checkEditable(item, item.author, item.isDeleted);
    checkRevision(item, null, body);
    const title = requireText(body, "title");
    item.revisions.push(snapshot(item, null));
    item.title = title;
    item.body = typeof body.body === "string" ? body.body : item.body;
    return saved(item);
  }

  function setLink(
    item: ItemRecord,
    key: "dependsOn" | "related" | "issues",
    id: number,
    isLinked: boolean,
  ): Response {
    checkNotDeleted(item);
    const others = item[key].filter((other) => other !== id);
    if (key === "related") {
      const other = findItem(id);
      other.related = other.related.filter((related) => related !== item.id);
    }
    if (isLinked) {
      const issue = findItem(id);
      if (issue.kind !== "issue") {
        throw new RequestError(400, "invalid_request", `#${id} is not an issue`);
      }
      if (key === "dependsOn" && dependsOn(issue, item.id)) {
        const message = `#${id} already depends on #${item.id}, directly or through other issues`;
        throw new RequestError(400, "invalid_request", message);
      }
      others.push(id);
    }
    item[key] = others.toSorted((a, b) => a - b);
    return saved(item);
  }

  /** Puts `child` under `parent`, or takes it from under `parent` with `isLinked` false. */
  function setParent(child: ItemRecord, parent: ItemRecord, isLinked: boolean): void {
    checkNotDeleted(child);
    checkNotDeleted(parent);
    for (const issue of [child, parent]) {
      if (issue.kind !== "issue") {
        throw new RequestError(400, "invalid_request", `#${issue.id} is not an issue`);
      }
    }
    if (!isLinked) {
      if (child.parent === parent.id) child.parent = null;
      return;
    }
    if (isUnder(parent, child.id)) {
      const message = `#${parent.id} is already under #${child.id}, directly or through other issues`;
      throw new RequestError(400, "invalid_request", message);
    }
    child.parent = parent.id;
  }

  /** Whether `item` is `ancestor`, or under it directly or through others. */
  function isUnder(item: ItemRecord, ancestor: number): boolean {
    return (
      item.id === ancestor || (item.parent !== null && isUnder(findItem(item.parent), ancestor))
    );
  }

  /** Whether `item` is `target`, or depends on it directly or through others. */
  function dependsOn(item: ItemRecord, target: number): boolean {
    return item.id === target || item.dependsOn.some((id) => dependsOn(findItem(id), target));
  }

  function deleteItem(item: ItemRecord): Response {
    checkDeletable(item, item.author, item.isDeleted);
    const dependents = items.filter((i) => !i.isDeleted && i.dependsOn.includes(item.id));
    if (dependents.length > 0) {
      const ids = dependents.map((i) => `#${i.id}`).join(", ");
      throw new RequestError(409, "has_dependents", `${ids} depends on #${item.id}`);
    }
    const children = items.filter((i) => !i.isDeleted && i.parent === item.id);
    if (children.length > 0) {
      const ids = children.map((i) => `#${i.id}`).join(", ");
      throw new RequestError(409, "has_dependents", `#${item.id} has sub-issues: ${ids}`);
    }
    item.revisions.push(snapshot(item, null));
    const wasOpen = isOpen(item);
    if (wasOpen) close(item);
    item.isDeleted = true;
    item.events.push(newEvent("deleted", now()));
    if (wasOpen && item.kind === "proposal") startTriggers(item, "closed");
    return saved(item);
  }

  function changeState(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    if (body.state === "closed") {
      if (!isOpen(item)) throw invalidState(item, "it is closed already");
      close(item);
      if (item.kind === "proposal") startTriggers(item, "closed");
      return saved(item);
    }
    if (body.state !== "open") {
      throw new RequestError(400, "invalid_request", "state must be open or closed");
    }
    if (isOpen(item) || isMerged(item)) {
      throw invalidState(item, "only a closed item that was not merged can be reopened");
    }
    if (item.kind === "proposal") {
      const wasDraft = item.events.findLast((event) => event.kind === "closed")?.detail === "draft";
      if (!wasDraft) checkHasBranch(item);
      checkBranchIsFree(item);
      if (item.branch !== null && !repository.branches.has(item.branch)) {
        throw new RequestError(409, "invalid_state", `the branch ${item.branch} is gone`);
      }
      item.isDraft = wasDraft;
    }
    item.state = "open";
    item.events.push(newEvent("reopened", now()));
    return saved(item);
  }

  function setBlocked(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    if (!isOpen(item)) throw invalidState(item, "only an open issue can be blocked");
    if (body.blockedReason === null) {
      if (item.blockedReason === null) throw invalidState(item, "it is not blocked");
      item.blockedReason = null;
      item.events.push(newEvent("unblocked", now()));
      return saved(item);
    }
    const reason = requireText(body, "blockedReason").trim();
    item.blockedReason = reason;
    item.events.push(newEvent("blocked", now(), { detail: reason }));
    return saved(item);
  }

  function setDraft(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    if (typeof body.isDraft !== "boolean") {
      throw new RequestError(400, "invalid_request", "isDraft must be true or false");
    }
    if (!isOpen(item)) throw invalidState(item, "only an open proposal can be a draft or ready");
    if (item.isDraft === body.isDraft) throw invalidState(item, "nothing to change");
    if (item.publishedUrl !== null) throw invalidState(item, "it cannot be a draft");
    if (!body.isDraft) checkHasBranch(item);
    item.isDraft = body.isDraft;
    item.events.push(newEvent(body.isDraft ? "drafted" : "readied", now()));
    return saved(item);
  }

  function setBranch(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    const branch = requireText(body, "branch");
    if (!isOpen(item)) throw invalidState(item, "only an open proposal can get another branch");
    if (branch === item.branch) throw invalidState(item, "nothing to change");
    if (branch === item.baseBranch) {
      throw new RequestError(400, "invalid_request", `#${item.id} merges into ${branch}`);
    }
    if (!repository.branches.has(branch)) {
      throw new RequestError(400, "invalid_request", `branch ${branch} does not exist`);
    }
    const commits = viewNewCommits(branch, item.baseBranch);
    if (commits.length === 0 && !item.isDraft) {
      const message = `${branch} has no commits that ${item.baseBranch} does not have`;
      throw new RequestError(400, "invalid_request", message);
    }
    checkBranchIsFree(item, branch);
    item.branch = branch;
    item.commits = commits;
    checkConflicts();
    startTriggers(item, "proposal");
    return saved(item);
  }

  function setBase(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    const base = requireText(body, "baseBranch");
    if (!repository.branches.has(base)) {
      throw new RequestError(400, "invalid_request", `branch ${base} does not exist`);
    }
    if (!isOpen(item)) {
      throw invalidState(item, "only an open proposal can get another base branch");
    }
    if (base === item.baseBranch) throw invalidState(item, "nothing to change");
    if (base === item.branch) {
      throw new RequestError(400, "invalid_request", `${base} is the branch of #${item.id}`);
    }
    item.events.push(newEvent("base_changed", now(), { detail: `${item.baseBranch} ${base}` }));
    item.baseBranch = base;
    item.verdict = null;
    if (item.branch !== null) item.commits = viewNewCommits(item.branch, base);
    checkConflicts();
    startAgain(item);
    return saved(item);
  }

  function checkBranchIsFree(item: ItemRecord, branch = item.branch): void {
    const other = items.find(
      (i) => i !== item && i.branch !== null && i.branch === branch && isOpen(i),
    );
    if (other) {
      throw new RequestError(409, "branch_has_proposal", `${branch} already has #${other.id}`);
    }
  }

  function setType(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    const type = readIssueType(body.issueType);
    if (type === item.issueType) return changed(item);
    item.issueType = type;
    item.events.push(newEvent("typed", now(), { detail: type }));
    return saved(item);
  }

  function judge(item: ItemRecord, body: Body): Response {
    checkCommit(item, body);
    const { verdict } = body;
    if (!isReady(item)) {
      throw invalidState(item, "only an open proposal that is not a draft gets a verdict");
    }
    if (verdict === null) {
      if (item.verdict === null) throw invalidState(item, "it has no verdict on its newest commit");
      item.verdict = null;
      item.events.push(newEvent("verdict_withdrawn", now(), { commit: headCommit(item) }));
      return saved(item);
    }
    if (verdict !== "approved" && verdict !== "changes_requested") {
      throw new RequestError(400, "invalid_request", "The verdict is unknown");
    }
    if (verdict === "approved") checkResolved(item);
    item.verdict = verdict;
    item.events.push(newEvent(verdict, now(), { commit: headCommit(item) }));
    if (verdict === "approved") startTriggers(item, "approved");
    return saved(item);
  }

  /** As if gh made pull request 100 + the id. A draft needs no approval. */
  function publish(item: ItemRecord, body: Body): Response {
    checkCommit(item, body);
    if (item.publishedUrl !== null) {
      const message = `#${item.id} is published already as ${item.publishedUrl}`;
      throw new RequestError(409, "invalid_state", message);
    }
    if (item.state !== "open") throw invalidState(item, "only an open proposal can be published");
    const isDraftPull = body.isDraft === true;
    if (!isDraftPull && item.isDraft) {
      throw invalidState(item, "it can be published only as a draft pull request");
    }
    if (!isDraftPull && item.verdict !== "approved") {
      const message = `#${item.id} is not approved at its newest commit; it can be published only as a draft pull request`;
      throw new RequestError(409, "not_approved", message);
    }
    const base = typeof body.base === "string" ? body.base : item.baseBranch;
    if (typeof body.base === "string" && !REMOTE_BRANCHES.branches.includes(base)) {
      const message = `${base} is not a branch of the remote ${REMOTE_BRANCHES.remote}`;
      throw new RequestError(400, "invalid_request", message);
    }
    item.publishedUrl = `https://github.com/example/app/pull/${100 + item.id}`;
    item.events.push(newEvent("published", now(), { detail: `${item.publishedUrl} ${base}` }));
    return saved(item);
  }

  function merge(item: ItemRecord, body: Body): Response {
    checkCommit(item, body);
    if (!isReady(item)) {
      throw invalidState(item, "only an open proposal that is not a draft can be merged");
    }
    if (item.publishedUrl !== null) {
      const message = `#${item.id} is published as ${item.publishedUrl}; merge it on GitHub`;
      throw new RequestError(409, "invalid_state", message);
    }
    for (const check of mergeConditions) check(item);
    if (item.mergeability !== "mergeable") {
      const message = `#${item.id} has conflicts in ${item.conflictPaths.join(", ")}`;
      throw new RequestError(409, "merge_conflict", message);
    }
    const [head, base] = [findCommit(headCommit(item)), repository.head(item.baseBranch)];
    const { files } = repository.merge(head, base);
    item.state = "closed";
    item.mergeability = "unknown";
    item.mergeCommit = fakeHash(`merge ${item.id}`);
    const isSquash = body.squash === true;
    const commit = describeCommit(item.mergeCommit, `Merge ${item.branch}`, !isSquash);
    repository.addMerge(item.baseBranch, commit, isSquash ? [base] : [base, head], files);
    checkConflicts();
    item.events.push(newEvent("merged", now(), { commit: headCommit(item) }));
    if (body.keepOpen !== true) closeFinishedIssues(item);
    const isUsed = items.some((i) => i !== item && i.issues.some((id) => item.issues.includes(id)));
    const keptBranchReason =
      body.deleteBranch === true && isUsed ? "it is used in another worktree" : null;
    if (body.deleteBranch === true && !isUsed) {
      item.events.push(newEvent("branch_deleted", now(), { detail: item.branch }));
      repository.branches.delete(item.branch ?? "");
    }
    const occasion = occasionOf(item, "merged", item.mergeCommit ?? "");
    if (occasion) commands.startTriggers(occasion, false);
    return saved(item, { keptBranchReason });
  }

  function closeFinishedIssues(merged: ItemRecord): void {
    for (const issue of items) {
      const isNeeded = items.some((i) => isReady(i) && i.issues.includes(issue.id));
      if (!merged.issues.includes(issue.id) || isNeeded || issue.state === "closed") continue;
      close(issue);
    }
  }

  function checkResolved(item: ItemRecord): void {
    const unresolved = item.comments.filter(isUnresolved).map((c) => `#${item.id}.${c.number}`);
    if (!requireResolved || unresolved.length === 0) return;
    const message = `unresolved comments: ${unresolved.join(" ")}`;
    throw new RequestError(409, "unresolved_comments", message);
  }

  function addComment(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    const text = requireText(body, "body");
    const target = typeof body.parent === "number" ? findComment(item, body.parent) : null;
    const position = readPosition(item, body);
    item.comments.push({
      number: item.comments.length + 1,
      parent: target && (target.parent ?? target.number),
      category: null,
      body: text,
      commit: headCommit(item),
      position,
      isResolved: false,
      author: USER,
      revision: 0,
      isDeleted: false,
      createdAt: now(),
    });
    return saved(item);
  }

  /** The line a comment is on. It has to be in the newest commit. */
  function readPosition(item: ItemRecord, body: Body): CommentRecord["position"] {
    const position = body.position as CommentRecord["position"] | undefined;
    if (!position) return null;
    checkCommit(item, body);
    const { path, line } = position;
    const text = findCommit(headCommit(item)).files.get(path) ?? "";
    if (splitLines(text)[line - 1] === undefined) {
      throw new RequestError(400, "invalid_request", `There is no ${path}:${line}`);
    }
    return { path, line };
  }

  function checkConflicts(): void {
    for (const item of items.filter((i) => i.kind === "proposal" && isOpen(i))) {
      if (item.branch === null || headCommit(item) === null) {
        item.mergeability = "unknown";
        continue;
      }
      const head = repository.head(item.branch);
      const { conflicts } = repository.merge(head, repository.head(item.baseBranch));
      item.conflictPaths = conflicts.map((file) => file.path);
      item.mergeability = conflicts.length > 0 ? "conflicting" : "mergeable";
    }
  }

  function findCommit(ref: string | null): CommitRecord {
    const commit = ref === null ? null : repository.find(ref);
    if (!commit) throw new RequestError(404, "not_found", `There is no branch or commit ${ref}`);
    return commit;
  }

  function viewDiff(item: ItemRecord, params: URLSearchParams): ProposalDiff {
    const to = findCommit(params.get("to") ?? headCommit(item));
    const base = findCommit(item.mergeCommit ?? item.baseBranch);
    const from = params.has("from")
      ? findCommit(params.get("from"))
      : repository.mergeBase(to, item.mergeCommit ? findCommit(base.parents[0] ?? null) : base);
    const files = foldFiles(repository.diff(from.files, to.files), params.get("path"));
    return { from: from.hash, to: to.hash, files };
  }

  function viewCommit(ref: string, params: URLSearchParams): CommitDetail {
    const commit = findCommit(ref);
    const { body, author, parents } = commit;
    const before = parents[0] ? findCommit(parents[0]).files : new Map<string, string>();
    const files = foldFiles(repository.diff(before, commit.files), params.get("path"));
    return { ...toCommit(commit), body, author, parents, files };
  }

  function listCommits(params: URLSearchParams): BranchCommits {
    const ref = params.get("ref") ?? BASE_BRANCH;
    const page = Number(params.get("page") ?? 1);
    const perPage = Number(params.get("perPage") ?? COMMITS_PER_PAGE);
    const base = new Set(repository.log(repository.head(BASE_BRANCH)));
    const commits = repository.log(findCommit(ref));
    const shared = commits.filter((commit) => base.has(commit));
    return {
      ref,
      baseBranch: BASE_BRANCH,
      ownCommits: commits.filter((commit) => !base.has(commit)).map(toCommit),
      sharedCommits: shared.slice((page - 1) * perPage, page * perPage).map(toCommit),
      page,
      perPage,
      total: shared.length,
    };
  }

  /** Splits `<branch or commit>/<path>`. No branch name can start another one. */
  function splitPlace(params: URLSearchParams) {
    const parts = (params.get("at") ?? "").split("/");
    for (let end = 1; end <= parts.length; end++) {
      const ref = parts.slice(0, end).join("/");
      const commit = repository.find(ref);
      if (commit) return { ref, commit, path: parts.slice(end).join("/") };
    }
    throw new RequestError(404, "not_found", `There is no branch or commit ${parts.join("/")}`);
  }

  function viewTree(params: URLSearchParams): Tree {
    const { ref, commit, path } = splitPlace(params);
    const prefix = path === "" ? "" : `${path}/`;
    const entries = new Map<string, Tree["entries"][number]>();
    for (const file of commit.files.keys()) {
      if (!file.startsWith(prefix)) continue;
      const [name = "", ...rest] = file.slice(prefix.length).split("/");
      entries.set(name, { name, kind: rest.length > 0 ? "directory" : "file" });
    }
    if (entries.size === 0) throw new RequestError(404, "not_found", `${ref} has no ${path}`);
    return {
      ref,
      path,
      entries: [...entries.values()].toSorted(
        (a, b) => a.kind.localeCompare(b.kind, "en") || a.name.localeCompare(b.name, "en"),
      ),
    };
  }

  function readFile(params: URLSearchParams) {
    const { ref, commit, path } = splitPlace(params);
    const text = commit.files.get(path);
    if (text === undefined) throw new RequestError(404, "not_found", `${ref} has no ${path}`);
    // A binary file keeps one byte in each character.
    const bytes = isBinary(text) ? Uint8Array.from(text, (c) => c.charCodeAt(0)) : text;
    return { ref, path, text, bytes, mediaType: mediaTypeOf(path) };
  }

  function viewFile(params: URLSearchParams): FileContent {
    const { ref, path, text, bytes, mediaType } = readFile(params);
    const isBinaryFile = isBinary(text);
    const lines = isBinaryFile ? [] : splitLines(text).map(highlight);
    const html =
      !isBinaryFile && /\.(md|markdown)$/i.test(path) ? renderMarkdown(text, kindOf) : null;
    const size = new Blob([bytes]).size;
    return { ref, path, size, mediaType, isBinary: isBinaryFile, lines, html };
  }

  function sendRaw(params: URLSearchParams): Response {
    const { bytes, mediaType } = readFile(params);
    const headers = {
      "Content-Type": mediaType,
      "Content-Security-Policy": "sandbox",
      "X-Content-Type-Options": "nosniff",
    };
    return new Response(bytes, { headers });
  }

  function viewConflicts(item: ItemRecord) {
    if (!isOpen(item)) throw invalidState(item, "it is closed");
    const [head, base] = [findCommit(item.branch), repository.head(item.baseBranch)];
    const { conflicts } = repository.merge(head, base);
    return { headCommit: head.hash, baseCommit: base.hash, files: conflicts };
  }

  function readResolution(item: ItemRecord, body: ConflictResolution) {
    const { headCommit: head, baseCommit, files: conflicts } = viewConflicts(item);
    if (body.headCommit !== head || body.baseCommit !== baseCommit) {
      throw new RequestError(409, "stale_commit", "A branch has newer commits");
    }
    const missing = conflicts.find(({ path }) => !body.files.some((file) => file.path === path));
    if (missing) {
      throw new RequestError(409, "merge_conflict", `${missing.path} is not resolved`);
    }
    const [branch, base] = [findCommit(head), findCommit(baseCommit)];
    const paths = new Set(conflicts.map((file) => file.path));
    return { branch, base, paths, files: repository.resolve(branch, base, body.files) };
  }

  function previewResolution(item: ItemRecord, body: ConflictResolution): Response {
    const { branch, paths, files } = readResolution(item, body);
    const diff = repository.diff(branch.files, files).filter((file) => paths.has(file.path));
    return Response.json({ files: diff });
  }

  function commitResolution(item: ItemRecord, body: ConflictResolution): Response {
    const { branch, base, files } = readResolution(item, body);
    const commit = describeCommit(
      fakeHash(`resolve ${branch.hash} ${base.hash}`),
      `Merge ${item.baseBranch} into ${item.branch}`,
      true,
    );
    repository.addMerge(item.branch ?? "", commit, [branch, base], files);
    item.commits.push(commit);
    item.verdict = null;
    checkConflicts();
    return saved(item);
  }

  /** Merges the base branch into the branch, as `lh pr update`; changes nothing on conflicts. */
  function update(item: ItemRecord, body: Body): Response {
    if (!isOpen(item)) throw invalidState(item, "only an open proposal can be updated");
    if (item.branch === null) {
      throw new RequestError(409, "invalid_state", `#${item.id} has no branch`);
    }
    checkCommit(item, body);
    const [head, base] = [findCommit(headCommit(item)), repository.head(item.baseBranch)];
    if (repository.mergeBase(head, base).hash === base.hash) return answerUpdate("up_to_date");
    const { files, conflicts } = repository.merge(head, base);
    if (conflicts.length > 0) {
      return answerUpdate("conflicts", { paths: conflicts.map((file) => file.path) });
    }
    const commit = describeCommit(
      fakeHash(`update ${head.hash} ${base.hash}`),
      `Merge ${item.baseBranch} into ${item.branch}`,
      true,
    );
    repository.addMerge(item.branch, commit, [head, base], files);
    item.commits.push(commit);
    item.verdict = null;
    item.updatedAt = now();
    revision++;
    checkConflicts();
    startTriggers(item, "proposal");
    return answerUpdate("merged", { commit: commit.hash });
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
    checkDeletable(item, comment.author, comment.isDeleted);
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
    item.reactions = item.reactions.filter(
      (r) => r.comment !== target || !isUser(r.author) || (!isOn && r.kind !== kind),
    );
    if (isOn) item.reactions.push({ comment: target, kind, author: USER });
    return changed(item);
  }

  function askAgent(item: ItemRecord, body: Body): Response {
    checkNotDeleted(item);
    if (findAgentRequest(item)?.seen === null) {
      throw new RequestError(409, "invalid_state", `A request for #${item.id} is waiting`);
    }
    const note = typeof body.note === "string" ? body.note.trim() : "";
    item.events.push(newEvent("asked", now(), { detail: note === "" ? null : note }));
    return changed(item);
  }

  function cancelAsk(item: ItemRecord): Response {
    if (findAgentRequest(item)?.seen !== null) {
      throw new RequestError(409, "invalid_state", `No request for #${item.id} is waiting`);
    }
    item.events.push(newEvent("ask_cancelled", now()));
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
      bodyHtml: isMarkdown ? renderMarkdown(source, kindOf) : null,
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

  /** What only issues have; null if it is none of it. */
  async function answerIssue(
    item: ItemRecord,
    request: Request,
    part = "",
    number = "",
  ): Promise<Response | null> {
    const readBody = async () => (await request.json()) as Body;
    const isLinked = request.method === "PUT";
    switch (`${request.method} ${part}${number && " :number"}`) {
      case "PUT blocked":
        return setBlocked(item, await readBody());
      case "PUT type":
        return setType(item, await readBody());
      case "PUT labels":
        return setLabels(item, await readBody());
      case "PUT dependencies :number":
      case "DELETE dependencies :number":
        return setLink(item, "dependsOn", Number(number), isLinked);
      case "PUT related :number":
      case "DELETE related :number":
        return setLink(item, "related", Number(number), isLinked);
      case "PUT parent :number":
      case "DELETE parent :number":
        setParent(item, findItem(Number(number)), isLinked);
        return saved(item);
      case "PUT sub-issues :number":
      case "DELETE sub-issues :number":
        setParent(findItem(Number(number)), item, isLinked);
        return saved(item);
    }
    return null;
  }

  /** What only proposals have; null if it is none of it. */
  async function answerProposal(
    item: ItemRecord,
    request: Request,
    part = "",
    detail = "",
  ): Promise<Response | null> {
    const readBody = async () => (await request.json()) as Body;
    const readConflictBody = async () => (await request.json()) as ConflictResolution;
    switch (`${request.method} ${part}${detail && ` ${detail}`}`) {
      case "GET diff":
        return Response.json(viewDiff(item, new URL(request.url).searchParams));
      case "GET conflicts":
        return Response.json(viewConflicts(item));
      case "GET remote-branches":
        return Response.json(REMOTE_BRANCHES);
      case "POST conflicts preview":
        return previewResolution(item, await readConflictBody());
      case "POST conflicts resolution":
        return commitResolution(item, await readConflictBody());
      case "POST check":
        return startCheck(item);
      case "POST verdicts":
        checkNotDeleted(item);
        return judge(item, await readBody());
      case "POST merge":
        checkNotDeleted(item);
        return merge(item, await readBody());
      case "POST update":
        checkNotDeleted(item);
        return update(item, await readBody());
      case "POST publish":
        checkNotDeleted(item);
        return publish(item, await readBody());
      case "PUT draft":
        return setDraft(item, await readBody());
      case "PUT branch":
        return setBranch(item, await readBody());
      case "PUT base":
        return setBase(item, await readBody());
      case `PUT issues ${detail}`:
      case `DELETE issues ${detail}`:
        return setLink(item, "issues", Number(detail), request.method === "PUT");
    }
    return null;
  }

  async function route(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const [root, resource, id, part, number, action, detail] = url.pathname.split("/").slice(1);
    if (root === "files" && request.method === "GET") return sendFile(Number(resource), url);
    const answer = await answerCommands(request, url.pathname.split("/").slice(2));
    if (answer) return answer;
    if (resource === "desk") return answerDesk(request, url, id);

    switch (`${request.method} ${resource}`) {
      case "GET repository":
        return Response.json(viewProject());
      case "PATCH settings":
        return changeSettings((await request.json()) as Body);
      case "GET branches":
        return Response.json({ branches: listBranches() });
      case "GET policy":
        return Response.json(viewText(policy));
      case "PUT policy":
        return changePolicy((await request.json()) as Body);
      case "GET templates":
        if (id !== "proposal") throw noSuchPage(url);
        return Response.json(viewText(proposalTemplate));
      case "PUT templates":
        if (id !== "proposal") throw noSuchPage(url);
        return changeProposalTemplate((await request.json()) as Body);
      case "GET patterns":
        return Response.json(memory.list());
      case "POST patterns":
        memory.add((await request.json()) as Body, now().slice(0, 10));
        return changes(memory.list());
      case "PATCH patterns":
        memory.edit(id ?? "", (await request.json()) as Body);
        return changes(memory.list());
      case "DELETE patterns":
        memory.forget(id ?? "");
        return changes(memory.list());
      case "GET labels":
        return Response.json(labels.list());
      case "POST labels":
        labels.create((await request.json()) as Body);
        return changes(labels.list());
      case "PATCH labels":
        return changeLabels("PATCH", url, (await request.json()) as Body);
      case "DELETE labels":
        return changeLabels("DELETE", url, {});
      case "GET revision":
        // A run that ends changes the data too.
        return Response.json({ revision: `${revision}.${commands.countEnded()}` });
      case "GET attachments":
        return previewAttachment(Number(id));
      case "DELETE attachments":
        return detach(Number(id));
    }
    if (resource === "commits" && request.method === "GET") {
      return Response.json(id ? viewCommit(id, url.searchParams) : listCommits(url.searchParams));
    }
    if (resource === "tree") return Response.json(viewTree(url.searchParams));
    if (resource === "blob") return Response.json(viewFile(url.searchParams));
    if (resource === "raw") return sendRaw(url.searchParams);
    const kind = KINDS.get(resource ?? "");
    if (!kind) throw noSuchPage(url);
    const readBody = async () => (await request.json()) as Body;
    if (!id) {
      if (request.method === "POST") {
        return kind === "issue" ? createIssue(await readBody()) : createProposal(await readBody());
      }
      const summaries = items
        .filter((i) => i.kind === kind && !i.isDeleted)
        .map((i) => viewSummary(i, items));
      return Response.json(listItems(summaries, url.searchParams));
    }

    const item = findItemOf(kind, Number(id));
    const ofKind =
      kind === "issue"
        ? await answerIssue(item, request, part, number)
        : await answerProposal(item, request, part, number);
    if (ofKind) return ofKind;
    if (request.method === "POST" && part === "attachments") return attach(item, url, request);
    const name = [request.method, part, number && ":number", action, detail && ":kind"]
      .filter(Boolean)
      .join(" ");
    switch (name) {
      case "GET":
        return Response.json(view(item));
      case "PATCH":
        return editItem(item, await readBody());
      case "DELETE":
        return deleteItem(item);
      case "PUT state":
        return changeState(item, await readBody());
      case "POST ask":
        return askAgent(item, await readBody());
      case "DELETE ask":
        return cancelAsk(item);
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
      const { code, message } = error;
      return Response.json({ error: { code, message } }, { status: error.status });
    }
  };
}

/** The fields of a trigger that a body sets. The events are checked by the commands. */
function readTriggerFields(body: Body): TriggerFields {
  const fields: TriggerFields = {};
  if (typeof body.name === "string") fields.name = body.name;
  if (Array.isArray(body.events)) fields.events = body.events.map(String) as TriggerEvent[];
  for (const key of ["branches", "paths", "commands"] as const) {
    if (Array.isArray(body[key])) fields[key] = body[key].map(String);
  }
  return fields;
}

/** The fields of a command that a body sets. */
function readFields(body: Body): CommandFields {
  const fields: CommandFields = {};
  for (const key of ["name", "description", "line", "dir"] as const) {
    if (typeof body[key] === "string") fields[key] = body[key];
  }
  if (Array.isArray(body.envFiles)) fields.envFiles = body.envFiles.map(String);
  if (Array.isArray(body.env)) {
    fields.env = (body.env as EnvVar[]).map(({ name, value }) => ({ name, value }));
  }
  if (typeof body.isShortcut === "boolean") fields.isShortcut = body.isShortcut;
  return fields;
}

/** Names of labels, checked before anything changes, as the server does in one transaction. */
function readNames(value: unknown): string[] {
  if (value === undefined) return [];
  if (Array.isArray(value) && value.every((name) => typeof name === "string")) {
    return value.map(cleanName);
  }
  throw new RequestError(400, "invalid_request", "labels must be a list of names");
}

/** What new issues and proposals have in common. */
/** Null or "" for none, as the real API. */
function readIssueType(value: unknown): IssueType | null {
  if (value === undefined || value === null || value === "") return null;
  const type = ISSUE_TYPES.find((name) => name === value);
  if (type) return type;
  const message = `there is no issue type ${String(value)} (types: ${ISSUE_TYPES.join(", ")})`;
  throw new RequestError(400, "invalid_request", message);
}

function readNew(body: Body) {
  const at = { createdAt: now(), updatedAt: now() };
  return { ...at, author: USER, body: typeof body.body === "string" ? body.body : "" };
}

function close(item: ItemRecord): void {
  item.events.push(newEvent("closed", now(), { detail: markOf(item) ?? "open" }));
  item.state = "closed";
  item.blockedReason = null;
  item.isDraft = false;
}

function describeCommit(hash: string, subject: string, isMerge: boolean): Commit {
  return { hash, subject, committedAt: now(), isReplaced: false, isMerge };
}

function answerUpdate(
  outcome: BranchUpdate["outcome"],
  fields: Partial<BranchUpdate> = {},
): Response {
  return Response.json({ outcome, commit: null, paths: [], ...fields } satisfies BranchUpdate);
}

function isOpen(item: ItemRecord): boolean {
  return item.state === "open";
}

function checkHasBranch(item: ItemRecord): void {
  if (item.branch === null) {
    throw new RequestError(409, "invalid_state", `#${item.id} has no branch`);
  }
}

/** Open and not a draft: it can get a verdict and be merged. */
function isReady(item: ItemRecord): boolean {
  return isOpen(item) && !item.isDraft;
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
    .map(({ title, body, replacedBy, replacedAt }) => ({ title, body, replacedBy, replacedAt }));
}

/** The text before the user edits or deletes it. */
function snapshot(item: ItemRecord, comment: CommentRecord | null): RevisionRecord {
  const by = { replacedBy: USER, replacedAt: now() };
  if (comment) return { comment: comment.number, title: null, body: comment.body, ...by };
  return { comment: null, title: item.title, body: item.body, ...by };
}

function checkRevision(item: ItemRecord, comment: CommentRecord | null, body: Body): void {
  const current =
    comment?.revision ?? item.revisions.filter((revision) => revision.comment === null).length;
  if (body.revision !== current) {
    throw new RequestError(409, "edit_conflict", "The text was changed after you opened it");
  }
}

/** The user edits their own text and what an agent wrote. */
function checkEditable(item: ItemRecord, author: Author, isDeleted: boolean): void {
  checkLive(item, isDeleted);
  if (author.kind !== "agent") checkAuthor(author);
}

/** Only the author deletes it. */
function checkDeletable(item: ItemRecord, author: Author, isDeleted: boolean): void {
  checkLive(item, isDeleted);
  checkAuthor(author);
}

function checkLive(item: ItemRecord, isDeleted: boolean): void {
  checkNotDeleted(item);
  if (isDeleted) throw new RequestError(409, "invalid_state", "It is deleted");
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

/** Refuses a change that the state or the mark of the item does not allow. */
function invalidState(item: ItemRecord, rule: string): RequestError {
  const mark = markOf(item);
  const state = mark === null ? item.state : `${item.state} (${mark})`;
  return new RequestError(409, "invalid_state", `#${item.id} is ${state}; ${rule}`);
}

function viewText(text: string): TextSetting {
  return { body: text, bodyHtml: renderMarkdown(text), revision: fakeHash(text) };
}

function noSuchPage(url: URL): RequestError {
  return new RequestError(404, "not_found", `No such page: ${url.pathname}`);
}

function now(): ItemEvent["createdAt"] {
  return new Date().toISOString().replace(/\.\d+Z$/, "Z");
}
