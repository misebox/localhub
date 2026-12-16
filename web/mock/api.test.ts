import { expect, test } from "bun:test";
import type { ItemList, ProposalSummary } from "../src/api/types.ts";
import { handleApi } from "./api.ts";

function proposals(query: string) {
  const url = new URL(`http://localhost/api/items?kind=proposal&${query}`);
  return handleApi("GET", url).body as ItemList<ProposalSummary>;
}

test("counts follow the search but not the state", () => {
  const { total, counts } = proposals("state=draft&q=LOGIN");
  expect(total).toBe(0);
  expect(counts).toEqual({ all: 2, open: 2 });
});

test("the active state leaves out merged and closed proposals", () => {
  const { items } = proposals("state=active");
  expect(items.map((item) => item.id)).toEqual([118, 116, 114, 113]);
});

test("proposals without a verdict go last in both directions", () => {
  for (const dir of ["asc", "desc"]) {
    const { items } = proposals(`state=active&sort=verdict&dir=${dir}`);
    expect(items.slice(2).map((item) => item.id)).toEqual([118, 116]);
  }
});

test("the second page starts after the first", () => {
  const first = proposals("state=all&perPage=10");
  const second = proposals("state=all&perPage=10&page=2");
  expect(second.items[0]?.id).toBeLessThan(first.items[9]?.id ?? 0);
});

test("an unknown path is a structured error", () => {
  const { status, body } = handleApi("GET", new URL("http://localhost/api/nothing"));
  expect(status).toBe(404);
  expect(body).toMatchObject({ error: { code: "not_found" } });
});
