import { expect, test } from "bun:test";
import type { LabelEntry } from "../api/types.ts";
import { findLabels } from "./findLabels.ts";

const all: LabelEntry[] = [
  { name: "UI", color: "red", issueCount: 2 },
  { name: "設計 メモ", color: "orange", issueCount: 1 },
  { name: "build", color: "amber", issueCount: 0 },
];

test("finds labels by a part of the name, in any case", () => {
  expect(findLabels(all, "u", [], 16).labels.map((label) => label.name)).toEqual(["UI", "build"]);
  expect(findLabels(all, "メモ", [], 16).labels.map((label) => label.name)).toEqual(["設計 メモ"]);
});

test("leaves out the labels the issue has", () => {
  expect(findLabels(all, "", ["ui"], 16).labels.map((label) => label.name)).toEqual([
    "設計 メモ",
    "build",
  ]);
});

test("offers a new name only when no label has it and it fits", () => {
  expect(findLabels(all, " docs ", [], 16).newName).toBe("docs");
  expect(findLabels(all, "ui", [], 16).newName).toBe(null);
  expect(findLabels(all, "docs", ["Docs"], 16).newName).toBe(null);
  expect(findLabels(all, "   ", [], 16).newName).toBe(null);
  expect(findLabels(all, "あいうえおかきくけこさしすせそた", [], 16).newName).not.toBe(null);
  expect(findLabels(all, "あいうえおかきくけこさしすせそたち", [], 16).newName).toBe(null);
});
