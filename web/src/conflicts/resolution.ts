import type { ConflictFile, ConflictSide, FileResolution, TextConflict } from "../api/types.ts";

export type Choice = ConflictSide | "both" | { text: string };
/** By the path for a whole file, or by `conflictKey`. */
export type Choices = Readonly<Record<string, Choice>>;

const MARKER = /^(<{7}|={7}|>{7})/m;

/** One conflict of a text file, by its place in the segments. */
export function conflictKey(path: string, segment: number): string {
  return `${path}#${segment}`;
}

export function chosenText(conflict: TextConflict, choice: Choice): string {
  if (typeof choice === "object") return endLine(choice.text);
  if (choice === "both") return endLine(conflict.branch) + conflict.base;
  return conflict[choice];
}

/** The whole file with the choices so far; what is left has conflict markers. */
export function buildContent(file: ConflictFile, choices: Choices): string {
  return file.segments
    .map((segment, i) => {
      if (segment.kind === "merged") return segment.text;
      const choice = choices[conflictKey(file.path, i)];
      return choice === undefined ? markConflict(segment) : chosenText(segment, choice);
    })
    .join("");
}

/** What to send for a file, or null while something in it is not chosen. */
export function resolveFile(file: ConflictFile, choices: Choices): FileResolution | null {
  const { path, kind } = file;
  const whole = choices[path];
  if (kind === "text") {
    const content = typeof whole === "object" ? whole.text : buildContent(file, choices);
    return MARKER.test(content) ? null : { path, content };
  }
  return whole === "branch" || whole === "base" ? { path, side: whole } : null;
}

export function resolveAll(
  files: readonly ConflictFile[],
  choices: Choices,
): FileResolution[] | null {
  const resolutions = files.flatMap((file) => resolveFile(file, choices) ?? []);
  return files.length > 0 && resolutions.length === files.length ? resolutions : null;
}

/** The lines next to a conflict, and how many lie between them. */
export function foldContext(text: string, isFirst: boolean, isLast: boolean, size = 3) {
  const lines = text.replace(/\n$/, "").split("\n");
  const head = isFirst ? 0 : size;
  const tail = isLast ? 0 : size;
  if (lines.length <= head + tail) return { head: lines, hidden: 0, tail: [] };
  return {
    head: lines.slice(0, head),
    hidden: lines.length - head - tail,
    tail: tail === 0 ? [] : lines.slice(-tail),
  };
}

function markConflict({ branch, base }: TextConflict): string {
  return `<<<<<<< branch\n${endLine(branch)}=======\n${endLine(base)}>>>>>>> base\n`;
}

function endLine(text: string): string {
  return text === "" || text.endsWith("\n") ? text : `${text}\n`;
}
