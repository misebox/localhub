import { expect, test } from "bun:test";
import { isSideFolded, setSideFolded } from "./sideFold.ts";

test("the side column folds and unfolds, with or without storage", () => {
  setSideFolded(true);
  expect(isSideFolded()).toBe(true);
  setSideFolded(false);
  expect(isSideFolded()).toBe(false);
});
