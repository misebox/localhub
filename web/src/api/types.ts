export type ItemKind = "issue" | "proposal";
export type IssueState = "open" | "blocked" | "closed";
export type ProposalState = "draft" | "open" | "merged" | "closed";
export type Verdict = "approved" | "changes_requested";
export type Mergeability = "mergeable" | "conflicting" | "unknown";

interface ItemSummary {
  id: number;
  title: string;
  commentCount: number;
  unresolvedCount: number;
  createdAt: string;
  updatedAt: string;
}

export interface IssueSummary extends ItemSummary {
  kind: "issue";
  state: IssueState;
  branches: string[];
  /** Issues it depends on that are not closed. */
  waitsFor: number[];
}

export interface ProposalSummary extends ItemSummary {
  kind: "proposal";
  state: ProposalState;
  branch: string | null;
  issues: number[];
  /** The last verdict, or null if there is none for the newest commit. */
  verdict: Verdict | null;
  mergeability: Mergeability;
}

export interface ItemList<T extends IssueSummary | ProposalSummary> {
  items: T[];
  page: number;
  perPage: number;
  total: number;
  /** Items in each state that match the other filters. */
  counts: Record<string, number>;
}

export interface Repository {
  name: string;
  baseBranch: string;
  userName: string;
}
