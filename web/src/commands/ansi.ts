/** Reads the colors that terminal programs write as ANSI escape codes. */

export interface AnsiStyle {
  color?: string | undefined;
  background?: string | undefined;
  isBold?: boolean;
  isDim?: boolean;
  isItalic?: boolean;
  isUnderlined?: boolean;
}

export interface AnsiSegment {
  text: string;
  style: AnsiStyle;
}

const ESC = "\u001b";
const CUBE = [0, 95, 135, 175, 215, 255];

/** A color of the 256 of a terminal: the first 16 follow the page's theme. */
function indexedColor(n: number): string | undefined {
  if (!Number.isInteger(n) || n < 0 || n > 255) return undefined;
  if (n < 16) return `var(--ansi-${n})`;
  if (n >= 232) {
    const level = 8 + (n - 232) * 10;
    return `rgb(${level}, ${level}, ${level})`;
  }
  const cube = n - 16;
  const [r, g, b] = [Math.floor(cube / 36), Math.floor(cube / 6) % 6, cube % 6].map(
    (step) => CUBE[step] ?? 0,
  );
  return `rgb(${r}, ${g}, ${b})`;
}

const isByte = (value: number | undefined) =>
  value !== undefined && Number.isInteger(value) && value >= 0 && value <= 255;

/** Reads `5;n` or `2;r;g;b` after a 38 or 48; gives the color and how many numbers it took. */
function extendedColor(params: readonly number[]): [string | undefined, number] {
  if (params[0] === 5) return [indexedColor(params[1] ?? -1), 2];
  if (params[0] === 2) {
    const [r, g, b] = params.slice(1, 4);
    return [isByte(r) && isByte(g) && isByte(b) ? `rgb(${r}, ${g}, ${b})` : undefined, 4];
  }
  return [undefined, 0];
}

/** The style after a Select Graphic Rendition code, `ESC [ params m`. */
function applySgr(style: AnsiStyle, params: readonly number[]): AnsiStyle {
  let next = { ...style };
  const codes = params.length === 0 ? [0] : params;
  for (let i = 0; i < codes.length; i += 1) {
    const code = codes[i] ?? 0;
    if (code === 0) next = {};
    else if (code === 1) next.isBold = true;
    else if (code === 2) next.isDim = true;
    else if (code === 3) next.isItalic = true;
    else if (code === 4) next.isUnderlined = true;
    else if (code === 22) {
      delete next.isBold;
      delete next.isDim;
    } else if (code === 23) delete next.isItalic;
    else if (code === 24) delete next.isUnderlined;
    else if (code >= 30 && code <= 37) next.color = indexedColor(code - 30);
    else if (code >= 90 && code <= 97) next.color = indexedColor(code - 90 + 8);
    else if (code === 39) delete next.color;
    else if (code >= 40 && code <= 47) next.background = indexedColor(code - 40);
    else if (code >= 100 && code <= 107) next.background = indexedColor(code - 100 + 8);
    else if (code === 49) delete next.background;
    else if (code === 38 || code === 48) {
      const [color, taken] = extendedColor(codes.slice(i + 1));
      if (code === 38) next.color = color;
      else next.background = color;
      i += taken;
    }
  }
  if (next.color === undefined) delete next.color;
  if (next.background === undefined) delete next.background;
  return next;
}

/**
 * A line as a terminal leaves it: what a carriage return goes back over is
 * written over, but the color codes in it still count.
 */
function overwrite(line: string): string {
  const trimmed = line.endsWith("\r") ? line.slice(0, -1) : line;
  const last = trimmed.lastIndexOf("\r");
  if (last === -1) return trimmed;
  const gone = trimmed.slice(0, last);
  const kept: string[] = [];
  let at = gone.indexOf(`${ESC}[`);
  while (at !== -1) {
    const end = gone.indexOf("m", at);
    if (end === -1) break;
    kept.push(gone.slice(at, end + 1));
    at = gone.indexOf(`${ESC}[`, end);
  }
  return kept.join("") + trimmed.slice(last + 1);
}

/** Where an escape sequence that starts at `start` ends, and its SGR numbers if it is one. */
function readEscape(text: string, start: number): { end: number; sgr?: number[] } {
  const kind = text[start + 1];
  if (kind === "[") {
    let end = start + 2;
    while (end < text.length) {
      const code = text.charCodeAt(end);
      if (code >= 0x40 && code <= 0x7e) break;
      end += 1;
    }
    if (end >= text.length) return { end: text.length };
    if (text[end] !== "m") return { end: end + 1 };
    const body = text.slice(start + 2, end);
    if (!/^[\d;]*$/.test(body)) return { end: end + 1 };
    const sgr = body === "" ? [] : body.split(";").map((part) => (part === "" ? 0 : Number(part)));
    return { end: end + 1, sgr };
  }
  if (kind === "]") {
    for (let end = start + 2; end < text.length; end += 1) {
      if (text[end] === "\u0007") return { end: end + 1 };
      if (text[end] === ESC && text[end + 1] === "\\") return { end: end + 2 };
    }
    return { end: text.length };
  }
  return { end: Math.min(start + 2, text.length) };
}

function isShown(code: number): boolean {
  return code === 0x0a || code === 0x09 || (code >= 0x20 && code !== 0x7f);
}

/** The text with its colors, without the escape codes and other control characters. */
export function parseAnsi(text: string): AnsiSegment[] {
  const source = text.split("\n").map(overwrite).join("\n");
  const segments: AnsiSegment[] = [];
  let style: AnsiStyle = {};
  let pending = "";
  const flush = () => {
    if (pending === "") return;
    const last = segments.at(-1);
    if (last && JSON.stringify(last.style) === JSON.stringify(style)) last.text += pending;
    else segments.push({ text: pending, style });
    pending = "";
  };
  let i = 0;
  while (i < source.length) {
    if (source[i] === ESC) {
      const { end, sgr } = readEscape(source, i);
      if (sgr) {
        flush();
        style = applySgr(style, sgr);
      }
      i = end;
      continue;
    }
    if (isShown(source.charCodeAt(i))) pending += source[i];
    i += 1;
  }
  flush();
  return segments;
}

/** The text as a terminal shows it, without colors. */
export function plainText(text: string): string {
  return parseAnsi(text)
    .map((segment) => segment.text)
    .join("");
}
