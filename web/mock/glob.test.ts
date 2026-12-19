import { expect, test } from "bun:test";
import { matches, matchesAny, problemOfList } from "./glob.ts";

test("patterns match as lh matches them", () => {
  const cases: [string, string, boolean][] = [
    ["main", "main", true],
    ["main", "mainline", false],
    ["feature/*", "feature/login", true],
    ["feature/*", "feature/a/b", false],
    ["v?", "v1", true],
    ["v?", "v10", false],
    ["src/**", "src/a/b.ts", true],
    ["src/**", "src", false],
    ["**.js", "deep/a.js", true],
    ["**/*.js", "a.js", true],
    ["**/docs/**", "docs/a.md", true],
    ["**/docs/**", "mydocs/a.md", false],
    ["src/**/*.test.ts", "src/a.test.ts", true],
    ["a.b+c", "a.b+c", true],
    ["a.b", "axb", false],
  ];
  for (const [pattern, name, expected] of cases) expect(matches([pattern], name)).toBe(expected);
});

test("the last line that matches decides, and no match is not included", () => {
  const patterns = ["src/**", "!src/**/*.test.ts"];
  expect(matches([], "anything")).toBe(true);
  expect(matches(patterns, "src/a.ts")).toBe(true);
  expect(matches(patterns, "src/a.test.ts")).toBe(false);
  expect(matches(patterns, "README.md")).toBe(false);
  expect(matches(["!main", "*"], "main")).toBe(true);
  expect(matchesAny(patterns, ["README.md", "src/a.ts"])).toBe(true);
  expect(matchesAny(patterns, [])).toBe(false);
  expect(matchesAny([], [])).toBe(true);
});

test("a list needs a pattern to include", () => {
  expect(problemOfList([])).toBeNull();
  expect(problemOfList(["src/**", "!src/x"])).toBeNull();
  expect(problemOfList(["!src/x"])).not.toBeNull();
  expect(problemOfList([""])).not.toBeNull();
  expect(problemOfList(["!"])).not.toBeNull();
});
