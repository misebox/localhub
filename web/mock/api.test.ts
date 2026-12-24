import { expect, test } from "bun:test";
import type {
  Branch,
  BranchCommits,
  Conflicts,
  FileContent,
  Issue,
  IssueSummary,
  Item,
  ItemList,
  Pattern,
  Proposal,
  ProposalDiff,
  ProposalSummary,
  DeskFile,
  DeskHit,
  DeskList,
  TextSetting,
} from "../src/api/types.ts";
import { createMockApi } from "./api.ts";

type Handle = ReturnType<typeof createMockApi>;

async function send(handle: Handle, method: string, path: string, body?: unknown) {
  const init = body === undefined ? { method } : { method, body: JSON.stringify(body) };
  const response = await handle(new Request(`http://localhost/api/${path}`, init));
  return { status: response.status, body: await response.json() };
}

async function listProposals(query: string): Promise<ItemList<ProposalSummary>> {
  return (await send(createMockApi(), "GET", `proposals?${query}`)).body;
}

test("counts follow the search but not the state", async () => {
  const { total, counts } = await listProposals("state=closed&q=LOGIN");
  expect(total).toBe(0);
  expect(counts).toEqual({ open: 2, closed: 0, all: 2 });
});

test("open proposals include drafts, and closed ones the merged", async () => {
  const open = await listProposals("state=open");
  expect(open.items.map((item) => item.id)).toEqual([118, 116, 114, 113]);
  expect(open.items.filter((item) => item.isDraft).map((item) => item.id)).toEqual([116]);
  const closed = await listProposals("state=closed&perPage=all");
  expect(closed.items.every((item) => item.state === "closed")).toBe(true);
  expect(closed.items.some((item) => item.isMerged)).toBe(true);
  const { status } = await send(createMockApi(), "GET", "proposals?state=draft");
  expect(status).toBe(400);
});

test("proposals without a verdict go last in both directions", async () => {
  for (const dir of ["asc", "desc"]) {
    const { items } = await listProposals(`state=open&sort=verdict&dir=${dir}`);
    expect(items.slice(1).map((item) => item.id)).toEqual([118, 116, 113]);
  }
});

test("an issue type is set, filtered by and cleared", async () => {
  const handle = createMockApi();
  const list = async (type: string) =>
    ((await send(handle, "GET", `issues?state=all&type=${type}`)).body as ItemList<IssueSummary>)
      .items;
  expect((await list("bug")).map((item) => item.id)).toEqual([112]);
  expect((await list("none")).every((item) => item.issueType === null)).toBe(true);

  expect((await send(handle, "PUT", "issues/117/type", { issueType: "task" })).status).toBe(400);
  const typed = await send(handle, "PUT", "issues/117/type", { issueType: "bug" });
  expect((typed.body as Issue).issueType).toBe("bug");
  expect((await list("bug")).map((item) => item.id)).toEqual([117, 112]);
  const cleared = (await send(handle, "PUT", "issues/117/type", { issueType: null })).body as Issue;
  expect(cleared.issueType).toBe(null);
  expect(cleared.events.filter((event) => event.kind === "typed").map((e) => e.detail)).toEqual([
    "bug",
    null,
  ]);
});

test("an id of the other kind is not found, and each kind has only its own routes", async () => {
  const handle = createMockApi();
  const proposal = await send(handle, "GET", "issues/118");
  expect(proposal).toMatchObject({
    status: 404,
    body: { error: { code: "not_found", message: "#118 is a proposal, not an issue" } },
  });
  const issue = await send(handle, "GET", "proposals/117/diff");
  expect(issue).toMatchObject({
    status: 404,
    body: { error: { code: "not_found", message: "#117 is an issue, not a proposal" } },
  });
  for (const [method, path] of [
    ["GET", "items"],
    ["GET", "items/117"],
    ["PUT", "issues/118/type"],
    ["PUT", "issues/118/state"],
    ["PUT", "proposals/118/type"],
    ["PUT", "proposals/118/labels"],
    ["PUT", "issues/117/draft"],
    ["POST", "issues/117/merge"],
  ] as const) {
    const body = method === "GET" ? undefined : {};
    expect([path, (await send(handle, method, path, body)).status]).toEqual([path, 404]);
  }
});

test("labels are made on first use, filtered by together and taken off when deleted", async () => {
  const handle = createMockApi();
  const ids = async (query: string) =>
    (
      (await send(handle, "GET", `issues?state=all&${query}`)).body as ItemList<IssueSummary>
    ).items.map((item) => item.id);
  expect(await ids("label=%E3%83%AD%E3%82%B0%E3%82%A4%E3%83%B3")).toEqual([112, 111]);
  expect(await ids("label=ui&label=%E3%83%AD%E3%82%B0%E3%82%A4%E3%83%B3")).toEqual([111]);

  const labeled = await send(handle, "PUT", "issues/117/labels", { labels: [" ui ", "docs"] });
  expect((labeled.body as Issue).labels).toEqual([
    { name: "docs", color: "teal" },
    { name: "UI", color: "magenta" },
  ]);
  expect(
    (await send(handle, "PUT", "issues/117/labels", { labels: ["x".repeat(17)] })).status,
  ).toBe(400);

  const renamed = await send(handle, "PATCH", "labels?name=docs", { name: "Docs", color: "teal" });
  expect(renamed.body.labels).toContainEqual({ name: "Docs", color: "teal", issueCount: 1 });
  expect((await send(handle, "PATCH", "labels?name=Docs", { name: "UI" })).status).toBe(400);
  await send(handle, "DELETE", "labels?name=ui");
  expect(await ids("label=ui")).toEqual([]);
  const issue = (await send(handle, "GET", "issues/117")).body as Issue;
  expect(issue.labels).toEqual([{ name: "Docs", color: "teal" }]);
  expect(issue.events.filter((event) => event.kind === "labeled").map((e) => e.detail)).toEqual([
    "UI",
    "docs",
  ]);
});

test("the second page starts after the first", async () => {
  const first = await listProposals("state=all&perPage=10");
  const second = await listProposals("state=all&perPage=10&page=2");
  expect(second.items[0]?.id).toBeLessThan(first.items[9]?.id ?? 0);
});

test("an unknown path is a structured error", async () => {
  const { status, body } = await send(createMockApi(), "GET", "nothing");
  expect(status).toBe(404);
  expect(body).toMatchObject({ error: { code: "not_found" } });
});

test("a reply to a reply goes to the thread", async () => {
  const { body } = await send(createMockApi(), "POST", "issues/111/comments", {
    body: "Agreed",
    parent: 2,
  });
  expect((body as Item).comments.at(-1)).toMatchObject({ number: 6, parent: 1 });
});

test("an edit keeps the old text and refuses an old revision", async () => {
  const handle = createMockApi();
  const edit = { body: "New", revision: 0 };
  const { body } = await send(handle, "PATCH", "issues/111/comments/1", edit);
  expect((body as Item).comments[0]).toMatchObject({ body: "New", revision: 1 });
  const history = await send(handle, "GET", "issues/111/revisions?comment=1");
  expect(history.body.revisions).toHaveLength(1);
  const again = await send(handle, "PATCH", "issues/111/comments/1", edit);
  expect(again.body.error.code).toBe("edit_conflict");
});

test("the user edits what an agent wrote, only the author deletes, and a needed issue stays", async () => {
  const handle = createMockApi();
  const edit = await send(handle, "PATCH", "issues/111/comments/4", { body: "x", revision: 1 });
  expect((edit.body as Item).comments[3]).toMatchObject({ body: "x", revision: 2 });
  const history = await send(handle, "GET", "issues/111/revisions?comment=4");
  expect(history.body.revisions.at(-1).replacedBy).toEqual({ kind: "human", name: "user" });
  const removal = await send(handle, "DELETE", "issues/111/comments/4");
  expect(removal.body.error.code).toBe("not_author");
  const deletion = await send(handle, "DELETE", "issues/111");
  expect(deletion.body.error.code).toBe("has_dependents");
});

test("a dependency cannot go in a circle, and related issues show on both sides", async () => {
  const handle = createMockApi();
  expect((await send(handle, "PUT", "issues/111/dependencies/112")).status).toBe(400);
  const { body } = await send(handle, "DELETE", "issues/112/dependencies/111");
  expect((body as Issue).dependsOn).toEqual([]);
  await send(handle, "PUT", "issues/111/related/112");
  const other: Issue = (await send(handle, "GET", "issues/112")).body;
  expect(other.related.map(({ id }) => id)).toEqual([111]);
  await send(handle, "DELETE", "issues/112/related/111");
  const issue: Issue = (await send(handle, "GET", "issues/111")).body;
  expect(issue.related).toEqual([]);
});

test("an issue has one parent, not under itself, and a parent with sub-issues stays", async () => {
  const handle = createMockApi();
  const parent: Issue = (await send(handle, "GET", "issues/111")).body;
  expect(parent.subIssues.map(({ id }) => id)).toEqual([1, 112, 115]);
  expect((await send(handle, "GET", "issues/112")).body.parent).toMatchObject({ id: 111 });
  const list: ItemList<IssueSummary> = (await send(handle, "GET", "issues?perPage=all")).body;
  expect(list.items.find(({ id }) => id === 112)?.parentId).toBe(111);
  expect((await send(handle, "PUT", "issues/111/parent/112")).status).toBe(400);
  const moved: Issue = (await send(handle, "PUT", "issues/117/sub-issues/112")).body;
  expect(moved.subIssues.map(({ id }) => id)).toEqual([112]);
  const deletion = await send(handle, "DELETE", "issues/117");
  expect(deletion.body.error.message).toBe("#117 has sub-issues: #112");
  await send(handle, "DELETE", "issues/112/parent/111");
  expect((await send(handle, "GET", "issues/112")).body.parent).toMatchObject({ id: 117 });
  const removed: Issue = (await send(handle, "DELETE", "issues/112/parent/117")).body;
  expect(removed.parent).toBeNull();
});

test("a deleted issue is closed, hidden in lists and keeps its history", async () => {
  const handle = createMockApi();
  const { body } = await send(handle, "DELETE", "issues/112");
  expect(body).toMatchObject({ isDeleted: true, state: "closed", body: null });
  const list = await send(handle, "GET", "issues?state=all");
  expect((list.body as ItemList<ProposalSummary>).items.some((i) => i.id === 112)).toBe(false);
  const history = await send(handle, "GET", "issues/112/revisions");
  expect(history.body.revisions).toHaveLength(1);
});

test("a merge needs an approval of the newest commit, then closes the issue", async () => {
  const handle = createMockApi();
  const { headCommit: commit } = (await send(handle, "GET", "proposals/118")).body;
  const early = await send(handle, "POST", "proposals/118/merge", { commit });
  expect(early.body.error.code).toBe("not_approved");
  const stale = await send(handle, "POST", "proposals/118/verdicts", {
    verdict: "approved",
    commit: "old",
  });
  expect(stale.body.error.code).toBe("stale_commit");
  await send(handle, "POST", "proposals/118/verdicts", { verdict: "approved", commit });
  const withdrawn = await send(handle, "POST", "proposals/118/verdicts", { verdict: null, commit });
  expect(withdrawn.body.verdict).toBeNull();
  await send(handle, "POST", "proposals/118/verdicts", { verdict: "approved", commit });
  const { body } = await send(handle, "POST", "proposals/118/merge", { commit });
  expect(body).toMatchObject({ state: "closed", isMerged: true });
  const states = (body as Proposal).issues.map(({ id, state }) => [id, state]);
  expect(states).toEqual([
    [111, "open"],
    [117, "closed"],
  ]);
});

test("an approved proposal is published once, and then not merged here", async () => {
  const handle = createMockApi();
  const { headCommit: commit } = (await send(handle, "GET", "proposals/118")).body;
  const early = await send(handle, "POST", "proposals/118/publish", { commit });
  expect(early.body.error.code).toBe("not_approved");
  await send(handle, "POST", "proposals/118/verdicts", { verdict: "approved", commit });
  const unknown = await send(handle, "POST", "proposals/118/publish", { commit, base: "dev" });
  expect(unknown.body.error.message).toBe("dev is not a branch of the remote origin");
  const { body } = await send(handle, "POST", "proposals/118/publish", { commit, base: "release" });
  const publishedUrl = "https://github.com/example/app/pull/218";
  expect(body).toMatchObject({ state: "open", publishedUrl });
  expect((body as Proposal).events.at(-1)).toMatchObject({
    kind: "published",
    detail: `${publishedUrl} release`,
  });
  const again = await send(handle, "POST", "proposals/118/publish", { commit });
  expect(again.body.error.code).toBe("invalid_state");
  const merge = await send(handle, "POST", "proposals/118/merge", { commit });
  expect(merge.body.error.message).toContain("merge it on GitHub");
});

test("a draft pull request needs no approval, and goes into the proposal's base", async () => {
  const handle = createMockApi();
  const remote = await send(handle, "GET", "proposals/118/remote-branches");
  expect(remote.body).toEqual({ remote: "origin", branches: ["main", "release"] });
  const { headCommit: commit } = (await send(handle, "GET", "proposals/118")).body;
  const { body } = await send(handle, "POST", "proposals/118/publish", { commit, isDraft: true });
  expect((body as Proposal).events.at(-1)).toMatchObject({
    kind: "published",
    detail: "https://github.com/example/app/pull/218 main",
  });
});

test("unresolved comments stop an approval only if the project asks for it", async () => {
  const handle = createMockApi({ requireResolved: true });
  const { headCommit: commit, approveBlockers } = (await send(handle, "GET", "proposals/113")).body;
  expect(approveBlockers).toEqual(["unresolved_comments"]);
  const verdict = { verdict: "approved", commit };
  const { body } = await send(handle, "POST", "proposals/113/verdicts", verdict);
  expect(body.error.code).toBe("unresolved_comments");
});

test("a draft without a branch cannot be ready, and is reopened as a draft", async () => {
  const handle = createMockApi();
  const ready = await send(handle, "PUT", "proposals/116/draft", { isDraft: false });
  expect(ready.body.error.code).toBe("invalid_state");
  const closed = await send(handle, "PUT", "proposals/116/state", { state: "closed" });
  expect(closed.body).toMatchObject({ state: "closed", isDraft: false });
  const reopened = await send(handle, "PUT", "proposals/116/state", { state: "open" });
  expect(reopened.body).toMatchObject({ state: "open", isDraft: true });
});

test("a draft gets a branch that no open proposal has, and is ready after that", async () => {
  const handle = createMockApi();
  const { branch, headCommit } = (await send(handle, "GET", "proposals/118")).body;
  const taken = await send(handle, "PUT", "proposals/116/branch", { branch });
  expect(taken.body.error.code).toBe("branch_has_proposal");
  await send(handle, "PUT", "proposals/118/state", { state: "closed" });
  const { body } = await send(handle, "PUT", "proposals/116/branch", { branch });
  expect(body).toMatchObject({ branch, headCommit });
  const ready = await send(handle, "PUT", "proposals/116/draft", { isDraft: false });
  expect(ready.body.isDraft).toBe(false);
});

test("an open proposal takes another branch, but not its base or a missing one", async () => {
  const handle = createMockApi();
  const { branch, headCommit } = (await send(handle, "GET", "proposals/118")).body as Proposal;
  const base = await send(handle, "PUT", "proposals/118/branch", { branch: "main" });
  expect(base.body.error.message).toBe("#118 merges into main");
  const missing = await send(handle, "PUT", "proposals/118/branch", { branch: "renamed" });
  expect(missing.body.error.message).toBe("branch renamed does not exist");
  const same = await send(handle, "PUT", "proposals/118/branch", { branch });
  expect(same.body.error.code).toBe("invalid_state");
  await send(handle, "POST", "branches", { name: "renamed", from: branch });
  const { body } = await send(handle, "PUT", "proposals/118/branch", { branch: "renamed" });
  expect(body).toMatchObject({ branch: "renamed", headCommit });
});

test("a new base branch takes back the verdict and is recorded", async () => {
  const handle = createMockApi();
  const list: ItemList<ProposalSummary> = (
    await send(handle, "GET", "proposals?state=open&verdict=approved")
  ).body;
  const id = list.items[0]?.id ?? 0;
  const { branch } = (await send(handle, "GET", `proposals/${id}`)).body as Proposal;
  const own = await send(handle, "PUT", `proposals/${id}/base`, { baseBranch: branch });
  expect(own.body.error.code).toBe("invalid_request");
  const missing = await send(handle, "PUT", `proposals/${id}/base`, { baseBranch: "release" });
  expect(missing.body.error.code).toBe("invalid_request");
  await send(handle, "POST", "branches", { name: "release" });
  const { body } = await send(handle, "PUT", `proposals/${id}/base`, { baseBranch: "release" });
  expect(body).toMatchObject({ baseBranch: "release", verdict: null });
  expect((body as Proposal).events.at(-1)).toMatchObject({
    kind: "base_changed",
    detail: "main release",
  });
});

test("a proposal whose branch is gone is not reopened", async () => {
  const handle = createMockApi();
  await send(handle, "POST", "branches", { name: "idea" });
  const idea = { title: "An idea", branch: "idea", isDraft: true };
  const { id } = (await send(handle, "POST", "proposals", idea)).body;
  await send(handle, "PUT", `proposals/${id}/state`, { state: "closed" });
  await send(handle, "DELETE", "branches?name=idea");
  const refused = await send(handle, "PUT", `proposals/${id}/state`, { state: "open" });
  expect(refused.body.error.message).toBe("the branch idea is gone");
  expect((await send(handle, "GET", `proposals/${id}`)).body.state).toBe("closed");
});

test("a blocked issue stays open, and closing takes the mark off", async () => {
  const handle = createMockApi();
  const blocked = await send(handle, "PUT", "issues/111/blocked", { blockedReason: "A key" });
  expect(blocked.body).toMatchObject({ state: "open", blockedReason: "A key" });
  const list = (await send(handle, "GET", "issues?state=open&perPage=all"))
    .body as ItemList<IssueSummary>;
  expect(list.items.find((item) => item.id === 111)?.blockedReason).toBe("A key");
  // #112 waits for it.
  const waiting = list.items.find((item) => item.id === 112);
  expect(waiting).toMatchObject({ blockedReason: null, blockedBy: [111] });
  expect((blocked.body as Issue).dependents[0]).toMatchObject({ id: 112, mark: "blocked" });
  const closed = await send(handle, "PUT", "issues/111/state", { state: "closed" });
  expect(closed.body).toMatchObject({ state: "closed", blockedReason: null });
  expect((await send(handle, "GET", "issues/112")).body.blockedBy).toEqual([]);
  const late = await send(handle, "PUT", "issues/111/blocked", { blockedReason: "Late" });
  expect(late.body.error.code).toBe("invalid_state");
});

test("a person has one reaction, which a new one replaces, and the last update stays", async () => {
  const handle = createMockApi();
  const path = "issues/111/comments/1/reactions";
  const before: Item = (await send(handle, "GET", "issues/111")).body;
  const kindsAfter = async (method: string, kind: string) => {
    const item: Item = (await send(handle, method, `${path}/${kind}`)).body;
    expect(item.updatedAt).toBe(before.updatedAt);
    return item.comments[0]?.reactions.map(
      (r) => `${r.kind}: ${r.authors.map((a) => a.name).join()}`,
    );
  };
  const agents = "explain: claude-code";
  expect(await kindsAfter("PUT", "done")).toEqual([agents, "done: user"]);
  expect(await kindsAfter("PUT", "ok")).toEqual(["ok: user", agents]);
  expect(await kindsAfter("PUT", "ok")).toEqual(["ok: user", agents]);
  expect(await kindsAfter("DELETE", "done")).toEqual(["ok: user", agents]);
  expect(await kindsAfter("DELETE", "ok")).toEqual([agents]);
});

test("a line comment follows its line, and is outdated once the line changes", async () => {
  const { comments }: Item = (await send(createMockApi(), "GET", "proposals/113")).body;
  const places = comments.flatMap(({ position }) => position ?? []);
  expect(places.map((p) => [p.line, p.currentLine, p.isOutdated])).toEqual([
    [12, 14, false],
    [30, null, true],
  ]);
  expect(places[1]?.excerpt.at(-1)?.html).toContain(" d = ");
});

test("a line comment needs a line of the newest commit", async () => {
  const handle = createMockApi();
  const { headCommit: commit } = (await send(handle, "GET", "proposals/113")).body;
  const write = (line: number) => {
    const position = { path: "src/login.ts", line };
    return send(handle, "POST", "proposals/113/comments", { body: "Why?", commit, position });
  };
  expect((await write(999)).status).toBe(400);
  const { comments }: Item = (await write(3)).body;
  expect(comments.at(-1)?.position).toMatchObject({ currentLine: 3, isOutdated: false });
});

test("a diff names renamed files and can start at any commit", async () => {
  const handle = createMockApi();
  const diff: ProposalDiff = (await send(handle, "GET", "proposals/118/diff")).body;
  expect(diff.files.map((f) => [f.oldPath, f.path, f.change])).toEqual([
    [null, "src/main.ts", "modified"],
    ["src/config.ts", "src/settings.ts", "renamed"],
  ]);
  const { commits }: Proposal = (await send(handle, "GET", "proposals/113")).body;
  const later: ProposalDiff = (
    await send(handle, "GET", `proposals/113/diff?from=${commits[1]?.hash}`)
  ).body;
  expect(later.files.map((f) => f.path)).toEqual(["src/login.ts"]);
});

test("large and generated files come folded, and whole when asked for by path", async () => {
  const handle = createMockApi();
  const diff: ProposalDiff = (await send(handle, "GET", "proposals/114/diff")).body;
  const folded = diff.files.filter((f) => f.folded !== null);
  expect(folded.map((f) => [f.path, f.folded, f.hunks.length, f.addedCount])).toEqual([
    ["docs/api-reference.md", "large", 0, 1200],
    ["src/__generated__/graphql.ts", "generated", 0, 40],
  ]);
  const path = encodeURIComponent("src/__generated__/graphql.ts");
  const one: ProposalDiff = (await send(handle, "GET", `proposals/114/diff?path=${path}`)).body;
  expect(one.files.map((f) => [f.path, f.folded, f.hunks.length > 0])).toEqual([
    ["src/__generated__/graphql.ts", null, true],
  ]);
  expect((await send(handle, "GET", "proposals/114/diff?path=nothing")).status).toBe(404);
});

test("a merge of the base branch into a proposal is marked", async () => {
  const handle = createMockApi();
  const { commits, headCommit }: Proposal = (await send(handle, "GET", "proposals/118")).body;
  expect(commits.map((c) => c.isMerge)).toEqual([false, true]);
  const head = (await send(handle, "GET", `commits/${headCommit}`)).body;
  expect([head.isMerge, head.parents.length]).toEqual([true, 2]);
});

test("a branch splits into its own commits and those of the base branch", async () => {
  const handle = createMockApi();
  const ref = encodeURIComponent("feature/issue-111-login");
  const own: BranchCommits = (await send(handle, "GET", `commits?ref=${ref}`)).body;
  expect(own.ownCommits.map((c) => c.subject)).toEqual(["Check the input", "Add the login form"]);
  expect(own.sharedCommits[0]?.subject).toBe("Merge feature/issue-107");
  expect((await send(handle, "GET", "commits?ref=main")).body.ownCommits).toEqual([]);
});

test("a place splits into a branch with slashes and a path", async () => {
  const at = encodeURIComponent("feature/issue-111-login/src");
  const { body } = await send(createMockApi(), "GET", `tree?at=${at}`);
  expect(body).toMatchObject({ ref: "feature/issue-111-login", path: "src" });
  expect(body.entries[0]).toEqual({ name: "api", kind: "directory" });
});

test("an image file has its media type, and its bytes as they are", async () => {
  const handle = createMockApi();
  const file: FileContent = (await send(handle, "GET", "blob?at=main/assets/icon.png")).body;
  expect(file).toMatchObject({ mediaType: "image/png", isBinary: true, lines: [] });
  const raw = await handle(new Request("http://localhost/api/raw?at=main/assets/icon.png"));
  expect(raw.headers.get("Content-Type")).toBe("image/png");
  expect(raw.headers.get("Content-Security-Policy")).toBe("sandbox");
  const bytes = new Uint8Array(await raw.arrayBuffer());
  expect(bytes.length).toBe(file.size);
  expect(bytes.slice(0, 4)).toEqual(new Uint8Array([0x89, 0x50, 0x4e, 0x47]));
});

test("settled conflicts make a merge commit that needs a new verdict", async () => {
  const handle = createMockApi();
  const conflicts: Conflicts = (await send(handle, "GET", "proposals/114/conflicts")).body;
  expect(conflicts.files.map((f) => [f.path, f.kind, f.deletedBy])).toEqual([
    ["assets/logo.png", "binary", null],
    ["docs/old-api.md", "deletion", "base"],
    ["src/api/session.ts", "text", null],
  ]);
  const { headCommit, baseCommit } = conflicts;
  const files = conflicts.files.map(({ path }) => ({ path, side: "base" }));
  const resolution = { headCommit, baseCommit, files };
  const part = await send(handle, "POST", "proposals/114/conflicts/resolution", {
    ...resolution,
    files: files.slice(1),
  });
  expect(part.body.error.message).toBe("assets/logo.png is not resolved");
  expect((await send(handle, "GET", "proposals/114")).body.isBehindBase).toBe(true);
  const { body } = await send(handle, "POST", "proposals/114/conflicts/resolution", resolution);
  expect(body).toMatchObject({ verdict: null, mergeability: { status: "mergeable", paths: [] } });
  expect(body.isBehindBase).toBe(false);
  const again = await send(handle, "POST", "proposals/114/conflicts/resolution", resolution);
  expect(again.body.error.code).toBe("stale_commit");
});

test("an update merges the base branch unless they conflict", async () => {
  const handle = createMockApi();
  const before: Proposal = (await send(handle, "GET", "proposals/113")).body;
  expect(before.isBehindBase).toBe(true);
  const update = (id: number, commit: string | null) =>
    send(handle, "POST", `proposals/${id}/update`, { commit });
  const stale = await update(113, "0000000");
  expect(stale.body.error.code).toBe("stale_commit");
  const merged = await update(113, before.headCommit);
  expect(merged.body).toMatchObject({ outcome: "merged", paths: [] });
  const after: Proposal = (await send(handle, "GET", "proposals/113")).body;
  expect(after).toMatchObject({ isBehindBase: false, headCommit: merged.body.commit });
  expect(after.commits.at(-1)?.subject).toBe("Merge main into feature/issue-111-login");
  expect((await update(113, after.headCommit)).body).toMatchObject({ outcome: "up_to_date" });

  const conflicting: Proposal = (await send(handle, "GET", "proposals/114")).body;
  const conflicts = await update(114, conflicting.headCommit);
  expect(conflicts.body).toEqual({
    outcome: "conflicts",
    commit: null,
    paths: ["assets/logo.png", "docs/old-api.md", "src/api/session.ts"],
  });
  const unchanged: Proposal = (await send(handle, "GET", "proposals/114")).body;
  expect(unchanged).toMatchObject({ headCommit: conflicting.headCommit, isBehindBase: true });
});

test("one request to an agent waits at a time, and it can be cancelled", async () => {
  const handle = createMockApi();
  const before: Item = (await send(handle, "GET", "issues/117")).body;
  const ask = () => send(handle, "POST", "issues/117/ask", { note: " Is it clear? " });
  const asked: Item = (await ask()).body;
  expect(asked.events.at(-1)).toMatchObject({ kind: "asked", detail: "Is it clear?" });
  expect(asked.updatedAt).toBe(before.updatedAt);
  expect((await ask()).status).toBe(409);
  expect((await send(handle, "DELETE", "issues/117/ask")).status).toBe(200);
  expect((await send(handle, "DELETE", "issues/117/ask")).status).toBe(409);
  expect((await ask()).status).toBe(200);
});

test("a new proposal takes its issue and title from the branch", async () => {
  const handle = createMockApi();
  const { branches } = (await send(handle, "GET", "branches")).body as { branches: Branch[] };
  const free = branches.find(({ issue, proposal }) => issue !== null && proposal === null);
  if (!free?.issue) throw new Error("No issue has a branch without a proposal");
  const { body } = await send(handle, "POST", "proposals", { branch: free.name });
  const created = body as Proposal;
  expect(created).toMatchObject({ state: "open", title: free.issue.title, branch: free.name });
  expect(created.issues.map(({ id }) => id)).toEqual([free.issue.id]);
  const again = await send(handle, "POST", "proposals", { branch: free.name });
  expect(again.body).toMatchObject({ error: { code: "branch_has_proposal" } });
});

test("a new issue gets the next number and its links", async () => {
  const handle = createMockApi();
  const first = (await send(handle, "POST", "issues", { title: "First" })).body as Issue;
  const draft = { title: "Second", dependsOn: [first.id] };
  const second = (await send(handle, "POST", "issues", draft)).body as Issue;
  expect(second.id).toBe(first.id + 1);
  expect(second.dependsOn.map(({ id }) => id)).toEqual([first.id]);
  expect((await send(handle, "POST", "issues", { title: " " })).status).toBe(400);
});

test("a reference goes to the page of the item's kind", async () => {
  const handle = createMockApi();
  const proposals = await send(handle, "GET", "proposals?state=all");
  const proposal = (proposals.body as ItemList<ProposalSummary>).items[0]?.id;
  const body = `See #1 and #${proposal}.2 and #9999`;
  const issue = (await send(handle, "POST", "issues", { title: "Refs", body })).body as Issue;
  expect(issue.bodyHtml).toContain('href="/issues/1"');
  expect(issue.bodyHtml).toContain(`href="/proposals/${proposal}#2"`);
  expect(issue.bodyHtml).toContain('href="/9999"');
});

test("a pattern is added first, edited and forgotten", async () => {
  const handle = createMockApi();
  const added = await send(handle, "POST", "patterns", { pattern: "Use bun", context: " " });
  expect(added.body.patterns[0]).toMatchObject({
    id: "p003",
    pattern: "Use bun",
    context: "general",
  });
  expect((await send(handle, "POST", "patterns", { pattern: " " })).status).toBe(400);
  const edited = await send(handle, "PATCH", "patterns/p003", { context: "web" });
  expect(edited.body.patterns[0]).toMatchObject({ pattern: "Use bun", context: "web" });
  await send(handle, "DELETE", "patterns/p003");
  expect((await send(handle, "GET", "patterns")).body.patterns.map((p: Pattern) => p.id)).toEqual([
    "p002",
    "p001",
  ]);
  expect((await send(handle, "DELETE", "patterns/p003")).status).toBe(404);
});

test("a policy saved over a newer one is refused", async () => {
  const handle = createMockApi();
  const { revision } = (await send(handle, "GET", "policy")).body as TextSetting;
  expect((await send(handle, "PUT", "policy", { body: "- One", revision })).status).toBe(200);
  expect((await send(handle, "PUT", "policy", { body: "- Two", revision })).status).toBe(409);
});

test("the proposal template is read and replaced", async () => {
  const handle = createMockApi();
  const shown = (await send(handle, "GET", "templates/proposal")).body as TextSetting;
  expect(shown.body).toContain("## What");
  const saved = await send(handle, "PUT", "templates/proposal", {
    body: "## Summary\n",
    revision: shown.revision,
  });
  expect((saved.body as TextSetting).body).toBe("## Summary\n");
  const stale = { body: "- Two", revision: shown.revision };
  expect((await send(handle, "PUT", "templates/proposal", stale)).status).toBe(409);
  expect((await send(handle, "GET", "templates/issue")).status).toBe(404);
});

test("desk files are made, replaced, moved, found and deleted inside their folder", async () => {
  const handle = createMockApi();
  const top = (await send(handle, "GET", "desk")).body as DeskList;
  expect(top.entries.map((entry) => entry.name)).toEqual(["logs", "notes", "todo.txt"]);
  const made = await send(handle, "PUT", "desk/file?path=research/a.md", { body: "# Cache\n" });
  const file = made.body as DeskFile;
  expect(file.bodyHtml).toContain("<h1>Cache</h1>");
  expect((await send(handle, "PUT", "desk/file?path=research/a.md", { body: "x" })).status).toBe(
    409,
  );
  const replaced = { body: "# Cache\nkeep it warm\n", revision: file.revision };
  expect((await send(handle, "PUT", "desk/file?path=research/a.md", replaced)).status).toBe(200);
  expect((await send(handle, "PUT", "desk/file?path=research/a.md", replaced)).status).toBe(409);
  const moved = await send(handle, "POST", "desk/move", {
    from: "research",
    to: "notes/research",
  });
  expect(moved.status).toBe(200);
  const found = (await send(handle, "GET", "desk/search?q=WARM")).body.hits as DeskHit[];
  expect(found).toEqual([{ path: "notes/research/a.md", line: 2, text: "keep it warm" }]);
  expect((await send(handle, "DELETE", "desk?path=notes")).status).toBe(409);
  expect((await send(handle, "DELETE", "desk?path=notes&recursive=1")).status).toBe(200);
  for (const path of ["../a", "/etc/hosts", "a//b", "notes/./a"]) {
    expect((await send(handle, "GET", `desk/file?path=${path}`)).status).toBe(400);
  }
  expect((await send(handle, "DELETE", "desk?path=")).status).toBe(400);
});
