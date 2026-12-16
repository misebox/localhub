import { expect, test } from "bun:test";
import { quoteText } from "./quote.ts";

test("every line is quoted, and the answer starts after a blank line", () => {
  expect(quoteText("one\n\ntwo\n")).toBe("> one\n>\n> two\n\n");
});

test("an empty selection quotes nothing", () => {
  expect(quoteText(" \n")).toBe("");
});
