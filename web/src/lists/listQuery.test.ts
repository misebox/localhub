import { expect, test } from "bun:test";
import { listApiPath, listHref, parseListQuery, sortBy } from "./listQuery.ts";

const defaults = parseListQuery("issue", "");

test("a URL without a query is the default list", () => {
  expect(defaults).toEqual({
    state: "open",
    q: "",
    verdict: "",
    type: "",
    labels: [],
    sort: "id",
    dir: "desc",
    page: 1,
    view: "list",
  });
  expect(listHref("issue", defaults)).toBe("/issues");
});

test("labels repeat in the URL and go to the API", () => {
  const href = listHref("issue", { labels: ["UI", "設計 メモ"] });
  expect(href).toBe("/issues?label=UI&label=%E8%A8%AD%E8%A8%88+%E3%83%A1%E3%83%A2");
  expect(parseListQuery("issue", new URL(href, "http://x").search).labels).toEqual([
    "UI",
    "設計 メモ",
  ]);
  expect(parseListQuery("proposal", "?label=UI").labels).toEqual([]);
  expect(listApiPath("issue", { labels: ["a", "b"] })).toContain("label=a&label=b");
});

test("only issues have a tree, which is one page", () => {
  const href = listHref("issue", { view: "tree" });
  expect(href).toBe("/issues?view=tree");
  expect(parseListQuery("issue", "?view=tree").view).toBe("tree");
  expect(parseListQuery("proposal", "?view=tree").view).toBe("list");
  expect(listApiPath("issue", { view: "tree" })).toContain("perPage=all");
});

test("a query survives the URL", () => {
  const query = {
    state: "all",
    q: "log in & out",
    verdict: "none",
    type: "",
    labels: [],
    sort: "title",
    dir: "asc",
    page: 3,
    view: "list",
  } as const;
  const href = listHref("proposal", query);
  expect(parseListQuery("proposal", new URL(href, "http://x").search)).toEqual(query);
});

test("only issues have a type filter, which goes to the API", () => {
  const href = listHref("issue", { type: "none" });
  expect(href).toBe("/issues?type=none");
  expect(parseListQuery("issue", "?type=bug").type).toBe("bug");
  expect(parseListQuery("proposal", "?type=bug").type).toBe("");
  expect(listApiPath("issue", { type: "bug" })).toContain("type=bug");
});

test("each kind has its own list in the API", () => {
  expect(listApiPath("issue", {})).toStartWith("/api/issues?state=open&");
  expect(listApiPath("proposal", {})).toStartWith("/api/proposals?state=open&");
});

test("unknown values fall back to the defaults", () => {
  const search = "?state=draft&verdict=approved&type=task&sort=verdict&dir=up&page=-2";
  expect(parseListQuery("issue", search)).toEqual(defaults);
});

test("a new column sorts in its own direction, the current one turns round", () => {
  const byTitle = sortBy("issue", { ...defaults, page: 4 }, "title");
  expect(byTitle).toMatchObject({ sort: "title", dir: "asc", page: 1 });
  expect(sortBy("issue", byTitle, "title")).toMatchObject({ sort: "title", dir: "desc" });
  expect(sortBy("issue", byTitle, "updatedAt")).toMatchObject({ sort: "updatedAt", dir: "desc" });
});

test("a column without a direction sorts in its own", () => {
  expect(parseListQuery("issue", "?sort=title").dir).toBe("asc");
});
