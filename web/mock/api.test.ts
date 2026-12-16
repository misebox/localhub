import { expect, test } from "bun:test";
import type { Item, ItemList, ProposalSummary } from "../src/api/types.ts";
import { createMockApi } from "./api.ts";

type Handle = ReturnType<typeof createMockApi>;

async function send(handle: Handle, method: string, path: string, body?: unknown) {
  const init = body === undefined ? { method } : { method, body: JSON.stringify(body) };
  const response = await handle(new Request(`http://localhost/api/${path}`, init));
  return { status: response.status, body: await response.json() };
}

async function listProposals(query: string): Promise<ItemList<ProposalSummary>> {
  return (await send(createMockApi(), "GET", `items?kind=proposal&${query}`)).body;
}

test("counts follow the search but not the state", async () => {
  const { total, counts } = await listProposals("state=draft&q=LOGIN");
  expect(total).toBe(0);
  expect(counts).toEqual({ all: 2, open: 2 });
});

test("the active state leaves out merged and closed proposals", async () => {
  const { items } = await listProposals("state=active");
  expect(items.map((item) => item.id)).toEqual([118, 116, 114, 113]);
});

test("proposals without a verdict go last in both directions", async () => {
  for (const dir of ["asc", "desc"]) {
    const { items } = await listProposals(`state=active&sort=verdict&dir=${dir}`);
    expect(items.slice(2).map((item) => item.id)).toEqual([118, 116]);
  }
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
  const { body } = await send(createMockApi(), "POST", "items/111/comments", {
    body: "Agreed",
    parent: 2,
  });
  expect((body as Item).comments.at(-1)).toMatchObject({ number: 6, parent: 1 });
});

test("an edit keeps the old text and refuses an old revision", async () => {
  const handle = createMockApi();
  const edit = { body: "New", revision: 0 };
  const { body } = await send(handle, "PATCH", "items/111/comments/1", edit);
  expect((body as Item).comments[0]).toMatchObject({ body: "New", revision: 1 });
  const history = await send(handle, "GET", "items/111/revisions?comment=1");
  expect(history.body.revisions).toHaveLength(1);
  const again = await send(handle, "PATCH", "items/111/comments/1", edit);
  expect(again.body.error.code).toBe("edit_conflict");
});

test("only the author can edit, and a needed issue cannot be deleted", async () => {
  const handle = createMockApi();
  const edit = await send(handle, "PATCH", "items/111/comments/4", { body: "x", revision: 1 });
  expect(edit.body.error.code).toBe("not_author");
  const deletion = await send(handle, "DELETE", "items/111");
  expect(deletion.body.error.code).toBe("has_dependents");
});

test("a deleted issue is closed, hidden in lists and keeps its history", async () => {
  const handle = createMockApi();
  const { body } = await send(handle, "DELETE", "items/112");
  expect(body).toMatchObject({ isDeleted: true, state: "closed", body: null });
  const list = await send(handle, "GET", "items?kind=issue&state=all");
  expect((list.body as ItemList<ProposalSummary>).items.some((i) => i.id === 112)).toBe(false);
  const history = await send(handle, "GET", "items/112/revisions");
  expect(history.body.revisions).toHaveLength(1);
});
