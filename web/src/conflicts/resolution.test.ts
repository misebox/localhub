import { expect, test } from "bun:test";
import type { ConflictFile } from "../api/types.ts";
import { buildContent, conflictKey, foldContext, resolveAll, resolveFile } from "./resolution.ts";

const base = { deletedBy: null, branchCommits: [], baseCommits: [] };
const text: ConflictFile = {
  ...base,
  path: "a.ts",
  kind: "text",
  segments: [
    { kind: "merged", text: "1\n" },
    { kind: "conflict", line: 2, branch: "x\n", base: "y\n", origin: "o\n" },
    { kind: "merged", text: "3\n" },
    { kind: "conflict", line: 4, branch: "", base: "z\n", origin: "p\n" },
  ],
};
const deletion: ConflictFile = {
  ...base,
  path: "b.md",
  kind: "deletion",
  deletedBy: "base",
  segments: [],
};
const [first, second] = [conflictKey("a.ts", 1), conflictKey("a.ts", 3)];

test("a file is resolved once every conflict has a choice", () => {
  expect(resolveFile(text, { [first]: "both" })).toBeNull();
  expect(resolveFile(text, { [first]: "both", [second]: "branch" })).toEqual({
    path: "a.ts",
    content: "1\nx\ny\n3\n",
  });
  const edited = { [first]: { text: "mine" }, [second]: "base" } as const;
  expect(resolveFile(text, edited)).toEqual({ path: "a.ts", content: "1\nmine\n3\nz\n" });
});

test("an edited file wins over the choices, but not with markers left in it", () => {
  const content = buildContent(text, { [first]: "branch" });
  expect(content).toContain("<<<<<<< branch\n=======\nz\n>>>>>>> base\n");
  expect(resolveFile(text, { "a.ts": { text: content } })).toBeNull();
  const choices = { [first]: "branch", "a.ts": { text: "all\n" } } as const;
  expect(resolveFile(text, choices)).toEqual({ path: "a.ts", content: "all\n" });
});

test("all files need a resolution", () => {
  const settled = { [first]: "base", [second]: "base" } as const;
  expect(resolveAll([text, deletion], settled)).toBeNull();
  expect(resolveAll([text, deletion], { ...settled, "b.md": "base" })?.[1]).toEqual({
    path: "b.md",
    side: "base",
  });
  const unsupported: ConflictFile = { ...deletion, path: "c", kind: "unsupported" };
  expect(resolveAll([unsupported], {})).toBeNull();
});

test("only the lines next to a conflict show", () => {
  const lines = "1\n2\n3\n4\n5\n";
  expect(foldContext(lines, true, false, 2)).toEqual({ head: [], hidden: 3, tail: ["4", "5"] });
  expect(foldContext(lines, false, false, 2)).toEqual({
    head: ["1", "2"],
    hidden: 1,
    tail: ["4", "5"],
  });
  expect(foldContext(lines, false, false, 3).hidden).toBe(0);
});
