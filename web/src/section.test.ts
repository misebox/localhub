import { expect, test } from "bun:test";
import { sectionOf } from "./section.ts";

test("a page belongs to the section of its path", () => {
  expect(sectionOf("/", null)).toBe("Overview");
  expect(sectionOf("/issues/new", null)).toBe("Issues");
  expect(sectionOf("/proposals", null)).toBe("Proposals");
  expect(sectionOf("/commits/main", null)).toBe("Branches");
  expect(sectionOf("/blob/main/a.txt", null)).toBe("Branches");
  expect(sectionOf("/docs", null)).toBe("Docs");
  expect(sectionOf("/scratch", null)).toBe("Scratch");
  expect(sectionOf("/activity", null)).toBe("Activity");
  expect(sectionOf("/settings/memory", null)).toBe("Settings");
  expect(sectionOf("/settings", null)).toBe("Settings");
});

test("an item page belongs to the section of its kind", () => {
  expect(sectionOf("/12", "issue")).toBe("Issues");
  expect(sectionOf("/12/files", "proposal")).toBe("Proposals");
});
