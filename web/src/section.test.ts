import { expect, test } from "bun:test";
import { sectionOf } from "./section.ts";

test("a page belongs to the section of its path", () => {
  expect(sectionOf("/")).toBe("Overview");
  expect(sectionOf("/issues/new")).toBe("Issues");
  expect(sectionOf("/proposals")).toBe("Proposals");
  expect(sectionOf("/commits/main")).toBe("Branches");
  expect(sectionOf("/blob/main/a.txt")).toBe("Branches");
  expect(sectionOf("/docs")).toBe("Docs");
  expect(sectionOf("/desk")).toBe("Desk");
  expect(sectionOf("/activity")).toBe("Activity");
  expect(sectionOf("/settings/memory")).toBe("Settings");
  expect(sectionOf("/settings")).toBe("Settings");
});

test("an item page belongs to the section of its kind", () => {
  expect(sectionOf("/issues/12")).toBe("Issues");
  expect(sectionOf("/proposals/12/files")).toBe("Proposals");
});
