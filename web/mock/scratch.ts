import type { ScratchEntry, ScratchFile, ScratchHit, ScratchList } from "../src/api/types.ts";
import { fakeHash } from "./data.ts";
import { RequestError } from "./errors.ts";
import { highlight } from "./highlight.ts";
import { renderMarkdown } from "./markdown.ts";
import { splitLines } from "./textDiff.ts";

const MEDIA_TYPES: Record<string, string> = {
  md: "text/markdown",
  txt: "text/plain",
  log: "text/plain",
  svg: "image/svg+xml",
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  gif: "image/gif",
  webp: "image/webp",
};

const PLAN = `# Search plan

- Index the titles first
- Then the bodies

Titles are **done**; bodies are next.
`;

const DIAGRAM = `<svg xmlns="http://www.w3.org/2000/svg" width="160" height="80"><rect width="160" height="80" rx="8" fill="#dbeafe"/><text x="80" y="45" font-size="14" text-anchor="middle">search flow</text></svg>
`;

interface FileRecord {
  content: string;
  modifiedAt: string;
}

/** The files of .localhub/scratch/ as `lh scratch` keeps them, in memory. */
export class Scratch {
  private files = new Map<string, FileRecord>();
  private folders = new Set<string>();
  /** The time of every folder. */
  private readonly at: string;

  constructor(at: string) {
    this.at = at;
    this.folders.add("notes");
    this.folders.add("logs");
    this.files.set("notes/search-plan.md", { content: PLAN, modifiedAt: at });
    this.files.set("notes/flow.svg", { content: DIAGRAM, modifiedAt: at });
    this.files.set("logs/test-run.log", {
      content: "bun test\n412 pass\n0 fail\n",
      modifiedAt: at,
    });
    this.files.set("todo.txt", { content: "Ask about the label colors\n", modifiedAt: at });
  }

  list(path: string): ScratchList {
    const folder = clean(path);
    if (folder !== "" && !this.folders.has(folder)) throw notFound(folder);
    const children = (all: Iterable<string>) =>
      [...all].filter((each) => parentOf(each) === folder).map(nameOf);
    const entries: ScratchEntry[] = [
      ...children(this.folders)
        .toSorted()
        .map((name) => ({ name, kind: "directory" as const, size: 0, modifiedAt: this.at })),
      ...children(this.files.keys())
        .toSorted()
        .map((name) => {
          const file = this.find(join(folder, name));
          return {
            name,
            kind: "file" as const,
            size: sizeOf(file.content),
            modifiedAt: file.modifiedAt,
          };
        }),
    ];
    return { path: folder, entries };
  }

  view(path: string): ScratchFile {
    const place = clean(path);
    const { content, modifiedAt } = this.find(place);
    const mediaType = mediaTypeOf(place);
    const isText = !mediaType.startsWith("image/") || mediaType === "image/svg+xml";
    const body = isText ? content : "";
    return {
      path: place,
      size: sizeOf(content),
      modifiedAt,
      mediaType,
      isText,
      body,
      revision: fakeHash(content),
      lines: body === "" ? [] : splitLines(body).map(highlight),
      bodyHtml: isText && place.endsWith(".md") ? renderMarkdown(body) : null,
    };
  }

  raw(path: string): Response {
    const place = clean(path);
    const headers = { "Content-Type": mediaTypeOf(place), "Content-Security-Policy": "sandbox" };
    return new Response(this.find(place).content, { headers });
  }

  /** `revision` null makes a new file; else it replaces the one with that revision. */
  write(path: string, body: string, revision: string | null, at: string): void {
    const place = clean(path);
    if (place === "") throw topFolder();
    const found = this.files.get(place);
    if (revision === null) {
      if (found || this.folders.has(place)) throw exists(place);
      this.makeParents(place);
    } else {
      if (!found) throw notFound(place);
      if (fakeHash(found.content) !== revision) {
        throw new RequestError(409, "edit_conflict", `${place} was changed after you opened it`);
      }
    }
    this.files.set(place, { content: body, modifiedAt: at });
  }

  makeFolder(path: string): void {
    const place = clean(path);
    if (place === "" || this.exists(place)) throw exists(place);
    this.makeParents(place);
    this.folders.add(place);
  }

  move(from: string, to: string): void {
    const [source, target] = [clean(from), clean(to)];
    if (source === "" || target === "") throw topFolder();
    if (!this.exists(source)) throw notFound(source);
    if (this.exists(target)) throw exists(target);
    if (isInside(target, source)) {
      throw new RequestError(400, "invalid_request", `${source} cannot go inside itself`);
    }
    this.makeParents(target);
    const moved = (path: string) =>
      isInside(path, source) ? target + path.slice(source.length) : path;
    this.files = new Map([...this.files].map(([path, file]) => [moved(path), file]));
    this.folders = new Set([...this.folders].map(moved));
  }

  delete(path: string, isRecursive: boolean): void {
    const place = clean(path);
    if (place === "") throw topFolder();
    if (this.files.delete(place)) return;
    if (!this.folders.has(place)) throw notFound(place);
    const inside = (each: string) => each !== place && isInside(each, place);
    const hasContent = [...this.files.keys(), ...this.folders].some(inside);
    if (hasContent && !isRecursive) {
      throw new RequestError(409, "invalid_state", `${place} is not empty`);
    }
    for (const each of this.files.keys()) if (inside(each)) this.files.delete(each);
    for (const each of this.folders) if (isInside(each, place)) this.folders.delete(each);
  }

  search(text: string): { query: string; hits: ScratchHit[] } {
    if (text === "")
      throw new RequestError(400, "invalid_request", "the text to search for is missing");
    const wanted = text.toLowerCase();
    const has = (value: string) => value.toLowerCase().includes(wanted);
    const hits: ScratchHit[] = [];
    for (const path of [...this.folders, ...this.files.keys()].toSorted()) {
      if (has(nameOf(path))) hits.push({ path, line: null, text: null });
      const file = this.files.get(path);
      if (!file || !this.view(path).isText) continue;
      file.content.split("\n").forEach((line, i) => {
        if (has(line)) hits.push({ path, line: i + 1, text: line.trim() });
      });
    }
    return { query: text, hits };
  }

  private exists(path: string): boolean {
    return this.files.has(path) || this.folders.has(path);
  }

  private find(path: string): FileRecord {
    const found = this.files.get(path);
    if (!found) {
      if (this.folders.has(path))
        throw new RequestError(400, "invalid_request", `${path} is a folder`);
      throw notFound(path);
    }
    return found;
  }

  private makeParents(path: string): void {
    for (let parent = parentOf(path); parent !== ""; parent = parentOf(parent)) {
      if (this.files.has(parent)) {
        throw new RequestError(400, "invalid_request", `a part of ${path} is a file, not a folder`);
      }
      this.folders.add(parent);
    }
  }
}

/** The path as lh checks it: relative, without empty, "." or ".." parts. */
function clean(path: string): string {
  const trimmed = path.endsWith("/") ? path.slice(0, -1) : path;
  if (path === "") return "";
  const parts = trimmed.split("/");
  if (trimmed.startsWith("/") || parts.some((part) => ["", ".", ".."].includes(part))) {
    const message = `invalid path: ${path} (give one inside .localhub/scratch/, such as notes/plan.md)`;
    throw new RequestError(400, "invalid_request", message);
  }
  return trimmed;
}

function isInside(path: string, folder: string): boolean {
  return path === folder || path.startsWith(`${folder}/`);
}

function parentOf(path: string): string {
  return path.split("/").slice(0, -1).join("/");
}

function nameOf(path: string): string {
  return path.split("/").at(-1) ?? path;
}

function join(folder: string, name: string): string {
  return folder === "" ? name : `${folder}/${name}`;
}

function sizeOf(content: string): number {
  return new Blob([content]).size;
}

/** The media type of a file from its extension, as `lh serve` has it. */
export function mediaTypeOf(path: string): string {
  return MEDIA_TYPES[path.split(".").at(-1)?.toLowerCase() ?? ""] ?? "application/octet-stream";
}

function notFound(path: string): RequestError {
  return new RequestError(404, "not_found", `there is no ${path} in .localhub/scratch/`);
}

function exists(path: string): RequestError {
  return new RequestError(409, "invalid_state", `${path} exists already`);
}

function topFolder(): RequestError {
  const message = "give a path inside .localhub/scratch/, not the folder itself";
  return new RequestError(400, "invalid_request", message);
}
