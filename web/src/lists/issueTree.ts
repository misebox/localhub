import type { IssueSummary } from "../api/types.ts";

/** Where a row is in the tree. */
export interface TreePlace {
  /** For each level above the row's own, whether its line goes on below the row. */
  lines: boolean[];
  /** Whether the row is the last one under its parent. Null for a root. */
  isLast: boolean | null;
}

export type IssueRow = IssueSummary & { place?: TreePlace };

/**
 * The issues as rows of a tree: under each one are its sub-issues. One whose parent
 * is not in the list is a root. Each issue is in one row. Siblings keep their order.
 */
export function toIssueTree(issues: readonly IssueSummary[]): IssueRow[] {
  const ids = new Set(issues.map(({ id }) => id));
  const rows: IssueRow[] = [];
  const shown = new Set<number>();

  function add(issue: IssueSummary, lines: boolean[], isLast: boolean | null): void {
    shown.add(issue.id);
    rows.push({ ...issue, place: { lines, isLast } });
    // Leaves out those shown already, in case the data has a cycle.
    const children = issues.filter(({ id, parentId }) => parentId === issue.id && !shown.has(id));
    const childLines = isLast === null ? [] : [...lines, !isLast];
    children.forEach((child, i) => add(child, childLines, i === children.length - 1));
  }

  for (const issue of issues) {
    if (issue.parentId === null || !ids.has(issue.parentId)) add(issue, [], null);
  }
  // Those in a cycle have no root above them.
  for (const issue of issues) if (!shown.has(issue.id)) add(issue, [], null);
  return rows;
}
