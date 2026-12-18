import { expect, test } from "bun:test";
import { titleOf } from "./title.ts";

test("the title names the repository, then the page", () => {
  expect(titleOf("sqbyte", "Proposals")).toBe("LH: sqbyte - Proposals");
  expect(titleOf("", "Proposals")).toBe("LH: Proposals");
  expect(titleOf("sqbyte", "")).toBe("LH: sqbyte");
  expect(titleOf("", "")).toBe("LH");
});
