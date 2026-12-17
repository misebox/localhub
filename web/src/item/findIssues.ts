import type { IssueSummary } from "../api/types.ts";

const MAX_FOUND = 8;

/** The first issues whose number starts with `query` (3 or #3) or whose title has it. */
export function findIssues(
  issues: readonly IssueSummary[],
  query: string,
  excluded: readonly number[],
): IssueSummary[] {
  const wanted = query.trim().toLowerCase();
  const number = wanted.replace(/^#/, "");
  return issues
    .filter(
      ({ id, title }) =>
        !excluded.includes(id) &&
        (String(id).startsWith(number) || title.toLowerCase().includes(wanted)),
    )
    .slice(0, MAX_FOUND);
}
