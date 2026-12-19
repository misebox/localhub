import { sendJson } from "../api/client.ts";
import type { Run, RunWithLog } from "../api/types.ts";
import { to } from "../project.ts";

export function runHref(id: number): string {
  return to(`/settings/runs/${id}`);
}

export function commandHref(name: string): string {
  return to(`/settings/commands/${encodeURIComponent(name)}`);
}

/** Runs a command on the newest commit of a branch, or of the base branch. */
export function startRun(name: string, branch?: string): Promise<RunWithLog> {
  const body = branch === undefined ? {} : { branch };
  return sendJson<RunWithLog>("POST", `/api/commands/${encodeURIComponent(name)}/runs`, body);
}

/** Where a run ran, such as "trigger check of #3". */
export function describeOrigin(
  run: Pick<Run, "origin" | "trigger" | "branch" | "proposal">,
): string {
  switch (run.origin) {
    case "cli":
      return `lh run on ${run.branch ?? "a detached HEAD"}`;
    case "shortcut":
    case "branch":
      return `on ${run.branch ?? ""}`;
    case "trigger":
      return run.proposal === null
        ? `trigger ${run.trigger ?? ""} on ${run.branch ?? ""}`
        : `trigger ${run.trigger ?? ""} of #${run.proposal}`;
  }
}

/** Splits lines of `NAME=value` into variables; null for a line without `=`. */
export function parseEnv(text: string): { name: string; value: string }[] | null {
  const lines = text.split("\n").filter((line) => line.trim() !== "");
  const env = lines.map((line) => {
    const at = line.indexOf("=");
    return at < 1 ? null : { name: line.slice(0, at).trim(), value: line.slice(at + 1) };
  });
  return env.every((variable) => variable !== null) ? env : null;
}

export function formatEnv(env: readonly { name: string; value: string }[]): string {
  return env.map(({ name, value }) => `${name}=${value}`).join("\n");
}

export function parseLines(text: string): string[] {
  return text
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line !== "");
}
