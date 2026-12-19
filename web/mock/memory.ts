import type { Pattern } from "../src/api/types.ts";
import { RequestError } from "./errors.ts";

const DEFAULT_CONTEXT = "general";

/** What `POST` and `PATCH /api/patterns` take. */
export interface PatternBody {
  pattern?: unknown;
  context?: unknown;
}

/** The learned patterns, newest first, as `lh memory` keeps them. */
export class Memory {
  private all: Pattern[];

  constructor(patterns: readonly Pattern[]) {
    this.all = patterns.map((pattern) => ({ ...pattern }));
  }

  list(): { patterns: Pattern[] } {
    return { patterns: this.all };
  }

  add(body: PatternBody, today: string): void {
    if (typeof body.pattern !== "string") {
      throw new RequestError(400, "invalid_request", "the pattern is missing");
    }
    const last = Math.max(0, ...this.all.map((pattern) => Number(pattern.id.slice(1)) || 0));
    this.all = [
      {
        id: `p${String(last + 1).padStart(3, "0")}`,
        context: contextOr(body.context),
        pattern: textOf(body.pattern),
        addedOn: today,
      },
      ...this.all,
    ];
  }

  edit(id: string, body: PatternBody): void {
    const found = this.find(id);
    if (typeof body.pattern === "string") found.pattern = textOf(body.pattern);
    if (typeof body.context === "string") found.context = contextOr(body.context);
  }

  forget(id: string): void {
    const found = this.find(id);
    this.all = this.all.filter((pattern) => pattern !== found);
  }

  private find(id: string): Pattern {
    const found = this.all.find((pattern) => pattern.id === id);
    if (!found) throw new RequestError(404, "not_found", `pattern ${id} not found`);
    return found;
  }
}

function textOf(pattern: string): string {
  if (pattern.trim() === "") throw new RequestError(400, "invalid_request", "the pattern is empty");
  return pattern;
}

function contextOr(context: unknown): string {
  return typeof context === "string" && context.trim() !== "" ? context : DEFAULT_CONTEXT;
}
