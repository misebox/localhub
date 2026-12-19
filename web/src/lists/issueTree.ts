import type { IssueSummary } from "../api/types.ts";

/** Where a row is in the tree. */
export interface TreePlace {
  /** For each level above the row's own, whether its line goes on below the row. */
  lines: boolean[];
  /** Whether the row is the last one under its parent. Null for a root. */
  isLast: boolean | null;
  /** Whether the issue, with those under it, is in a row above too. */
  isRepeated: boolean;
}

export type IssueRow = IssueSummary & { place?: TreePlace };

/**
 * The issues as rows of a tree: under each one are those it depends on. One that
 * several depend on is under each of them. Siblings keep their order.
 */
export function toIssueTree(issues: readonly IssueSummary[]): IssueRow[] {
  const isRoot = (issue: IssueSummary) =>
    !issues.some(({ dependsOn }) => dependsOn.includes(issue.id));
  const rows: IssueRow[] = [];
  const shown = new Set<number>();

  function add(issue: IssueSummary, lines: boolean[], isLast: boolean | null): void {
    const children = issues.filter(({ id }) => issue.dependsOn.includes(id));
    const isRepeated = shown.has(issue.id);
    rows.push({ ...issue, place: { lines, isLast, isRepeated } });
    if (isRepeated) return;
    shown.add(issue.id);
    const childLines = isLast === null ? [] : [...lines, !isLast];
    children.forEach((child, i) => add(child, childLines, i === children.length - 1));
  }

  for (const issue of issues) if (isRoot(issue)) add(issue, [], null);
  return rows;
}
