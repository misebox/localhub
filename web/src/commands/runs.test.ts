import { expect, test } from "bun:test";
import { describeOrigin, formatEnv, parseEnv, parseLines } from "./runs.ts";

test("variables are NAME=value lines, and the value can hold =", () => {
  expect(parseEnv("A=1\n\nB = x=y\n")).toEqual([
    { name: "A", value: "1" },
    { name: "B", value: " x=y" },
  ]);
  expect(parseEnv("A=1\nno value")).toBeNull();
  expect(formatEnv([{ name: "A", value: "1" }])).toBe("A=1");
});

test("a list of paths leaves out blank lines", () => {
  expect(parseLines(" .env \n\nweb/.env\n")).toEqual([".env", "web/.env"]);
});

test("a run says where it ran", () => {
  expect(describeOrigin({ origin: "proposal_check", branch: "x", proposal: 3 })).toBe(
    "Proposal Check of #3",
  );
  expect(describeOrigin({ origin: "branch", branch: "x", proposal: null })).toBe("on x");
});
