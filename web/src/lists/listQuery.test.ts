import { expect, test } from "bun:test";
import { listHref, parseListQuery, sortBy } from "./listQuery.ts";

const defaults = parseListQuery("issue", "");

test("a URL without a query is the default list", () => {
  expect(defaults).toEqual({
    state: "open",
    q: "",
    verdict: "",
    sort: "id",
    dir: "desc",
    page: 1,
  });
  expect(listHref("issue", defaults)).toBe("/issues");
});

test("a query survives the URL", () => {
  const query = {
    state: "all",
    q: "log in & out",
    verdict: "none",
    sort: "title",
    dir: "asc",
    page: 3,
  } as const;
  const href = listHref("proposal", query);
  expect(parseListQuery("proposal", new URL(href, "http://x").search)).toEqual(query);
});

test("unknown values fall back to the defaults", () => {
  const search = "?state=merged&verdict=approved&sort=verdict&dir=up&page=-2";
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
