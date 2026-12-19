import { describe, expect, test } from "bun:test";
import { parseAnsi, plainText } from "./ansi.ts";

const ESC = "\u001b";

describe("parseAnsi", () => {
  test("leaves text without codes as one plain segment", () => {
    expect(parseAnsi("hello\n│ box")).toEqual([{ text: "hello\n│ box", style: {} }]);
  });

  test("reads the basic and bright colors and resets", () => {
    expect(parseAnsi(`${ESC}[31mred${ESC}[0m ${ESC}[1;92mok${ESC}[m`)).toEqual([
      { text: "red", style: { color: "var(--ansi-1)" } },
      { text: " ", style: {} },
      { text: "ok", style: { isBold: true, color: "var(--ansi-10)" } },
    ]);
  });

  test("reads 256 colors and true colors", () => {
    expect(parseAnsi(`${ESC}[38;5;196ma${ESC}[48;2;1;2;3mb`)).toEqual([
      { text: "a", style: { color: "rgb(255, 0, 0)" } },
      { text: "b", style: { color: "rgb(255, 0, 0)", background: "rgb(1, 2, 3)" } },
    ]);
    expect(parseAnsi(`${ESC}[38;5;244mgray`)).toEqual([
      { text: "gray", style: { color: "rgb(128, 128, 128)" } },
    ]);
  });

  test("turns attributes off one by one", () => {
    expect(parseAnsi(`${ESC}[1;3;4ma${ESC}[22;23mb${ESC}[24;39mc`)).toEqual([
      { text: "a", style: { isBold: true, isItalic: true, isUnderlined: true } },
      { text: "b", style: { isUnderlined: true } },
      { text: "c", style: {} },
    ]);
  });

  test("drops other escape sequences and control characters", () => {
    expect(parseAnsi(`${ESC}[2K${ESC}]0;title\u0007a\u0008b${ESC}[?25l`)).toEqual([
      { text: "ab", style: {} },
    ]);
  });

  test("writes over what a carriage return goes back over, keeping its colors", () => {
    expect(parseAnsi(`${ESC}[32m10%\r50%\r100%\r\ndone`)).toEqual([
      { text: "100%\ndone", style: { color: "var(--ansi-2)" } },
    ]);
  });

  test("ignores a broken code at the end", () => {
    expect(parseAnsi(`a${ESC}[3`)).toEqual([{ text: "a", style: {} }]);
  });
});

test("plainText leaves out the codes", () => {
  expect(plainText(`${ESC}[31mred${ESC}[0m and ${ESC}[1mbold${ESC}[m\n`)).toBe("red and bold\n");
});
