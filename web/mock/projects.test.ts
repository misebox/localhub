import { expect, test } from "bun:test";
import type {
  ActivityEntry,
  CleanResult,
  GlobalSettings,
  Item,
  ProjectSize,
  ProjectSummary,
  Registration,
  UpdateResult,
  UpdateStatus,
} from "../src/api/types.ts";
import { createMockServer } from "./projects.ts";

async function send(
  handle: ReturnType<typeof createMockServer>,
  method: string,
  path: string,
  body?: unknown,
) {
  const init = body === undefined ? { method } : { method, body: JSON.stringify(body) };
  const response = await handle(new Request(`http://localhost${path}`, init));
  return { status: response.status, body: await response.json() };
}

test("every project is listed, and its API is under its name", async () => {
  const handle = createMockServer();
  const { body } = await send(handle, "GET", "/api/projects");
  const projects = (body as { projects: ProjectSummary[] }).projects;
  expect(projects.map((p) => p.urlName).toSorted()).toEqual(["example", "my-app", "old-app"]);
  const found = projects.filter((p) => !p.isMissing);
  expect(found).toHaveLength(2);
  expect(found.every((p) => p.openIssues > 0 && p.problem === null)).toBe(true);

  const repository = await send(handle, "GET", "/api/projects/my-app/repository");
  expect(repository.body.name).toBe("my.app");
  expect((await send(handle, "GET", "/api/projects/nope/repository")).status).toBe(404);
});

test("links in text go to the project's pages", async () => {
  const handle = createMockServer();
  const list = await send(handle, "GET", "/api/projects/my-app/items?kind=issue&state=all");
  for (const { id } of list.body.items as { id: number }[]) {
    const item = (await send(handle, "GET", `/api/projects/my-app/items/${id}`)).body as Item;
    expect(item.bodyHtml ?? "").not.toMatch(/(href|src)="\/(?!projects\/my-app\/)/);
    for (const file of item.attachments) expect(file.url).toStartWith("/projects/my-app/files/");
  }
});

test("a project is hidden, renamed, and no two have one name in URLs", async () => {
  const handle = createMockServer();
  const hidden = await send(handle, "PATCH", "/api/projects/example/registration", {
    isVisible: false,
  });
  expect(hidden.body as Registration).toEqual({
    name: "example",
    urlName: "example",
    isVisible: false,
  });
  const clash = await send(handle, "PATCH", "/api/projects/example/registration", {
    name: "MY.APP",
  });
  expect([clash.status, clash.body.error.code]).toEqual([409, "name_taken"]);
  expect(
    (await send(handle, "PATCH", "/api/projects/example/registration", { name: "a b" })).status,
  ).toBe(400);
  const renamed = await send(handle, "PATCH", "/api/projects/example/registration", {
    name: "demo.x",
  });
  expect(renamed.body.urlName).toBe("demo-x");
  expect((await send(handle, "GET", "/api/projects/demo-x/repository")).status).toBe(200);
});

test("only a project whose folder is gone is taken out", async () => {
  const handle = createMockServer();
  const refused = await send(handle, "DELETE", "/api/projects/example/registration");
  expect([refused.status, refused.body.error.code]).toEqual([409, "invalid_state"]);
  const { body } = await send(handle, "DELETE", "/api/projects/old-app/registration");
  const left = (body as { projects: ProjectSummary[] }).projects.map((p) => p.name);
  expect(left.toSorted()).toEqual(["example", "my.app"]);
  expect((await send(handle, "DELETE", "/api/projects/old-app/registration")).status).toBe(404);
});

test("the global settings change, within the ports", async () => {
  const handle = createMockServer();
  const changed = await send(handle, "PATCH", "/api/global-settings", {
    port: 4000,
    strictPort: true,
  });
  expect(changed.body as GlobalSettings).toMatchObject({ port: 4000, strictPort: true });
  expect((await send(handle, "PATCH", "/api/global-settings", { port: 0 })).status).toBe(400);
  const zoned = await send(handle, "PATCH", "/api/global-settings", { timeZone: "Asia/Tokyo" });
  expect((zoned.body as GlobalSettings).timeZone).toBe("Asia/Tokyo");
  const outside = { timeZone: "../etc/passwd" };
  expect((await send(handle, "PATCH", "/api/global-settings", outside)).status).toBe(400);
  const before = (await send(handle, "GET", "/api/revision")).body.revision;
  await send(handle, "PATCH", "/api/global-settings", { strictPort: false });
  expect((await send(handle, "GET", "/api/revision")).body.revision).not.toBe(before);
});

test("one project is updated, and its size is read apart and cleaned", async () => {
  const handle = createMockServer();
  const size = await send(handle, "GET", "/api/projects/example/size");
  expect((size.body as ProjectSize).worktreeBytes).toBeGreaterThan(0);
  const cleaned = await send(handle, "POST", "/api/projects/example/clean", { cache: true });
  expect((cleaned.body as CleanResult).freedBytes).toBeGreaterThan(0);
  const smaller = (await send(handle, "GET", "/api/projects/example/size")).body as ProjectSize;
  expect(smaller.cacheBytes).toBe(0);
  expect(smaller.worktreeBytes).toBeLessThan((size.body as ProjectSize).worktreeBytes);
  expect((await send(handle, "GET", "/api/update")).body as UpdateStatus).toMatchObject({
    outdated: ["my.app"],
    restarts: true,
  });
  const updated = await send(handle, "POST", "/api/update", { project: "my-app" });
  expect(updated.body as UpdateResult).toEqual({ restarts: true, failures: [] });
  const after = (await send(handle, "GET", "/api/update")).body as UpdateStatus;
  expect([after.outdated, after.restarts]).toEqual([[], false]);
  expect((await send(handle, "POST", "/api/update", { project: "nope" })).status).toBe(404);
});

test("requests that change something or fail are logged, newest first", async () => {
  const handle = createMockServer();
  await send(handle, "PATCH", "/api/projects/my-app/registration", { isVisible: false });
  await send(handle, "GET", "/api/projects/my-app/repository");
  await send(handle, "GET", "/api/projects/nope/repository");
  const all = (await send(handle, "GET", "/api/activity")).body as { entries: ActivityEntry[] };
  expect(all.entries.slice(0, 2).map((e) => [e.method, e.path, e.status, e.project])).toEqual([
    ["GET", "/api/projects/nope/repository", 404, "nope"],
    ["PATCH", "/api/projects/my-app/registration", 200, "my-app"],
  ]);
  const mine = await send(handle, "GET", "/api/projects/my-app/activity");
  const entries = (mine.body as { entries: ActivityEntry[] }).entries;
  expect(entries.length).toBeGreaterThan(0);
  expect(entries.every((e) => e.project === "my-app")).toBe(true);
});
