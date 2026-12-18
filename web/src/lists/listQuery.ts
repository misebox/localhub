import { ISSUE_TYPES, type ItemKind } from "../api/types.ts";

export type SortDirection = "asc" | "desc";
/** `tree` is only for issues: by dependency, all on one page. */
export type ListView = "list" | "tree";

export interface ListQuery {
  state: string;
  q: string;
  verdict: string;
  /** An issue type or "none"; empty for all. */
  type: string;
  /** Only issues that have all of these. */
  labels: readonly string[];
  sort: string;
  dir: SortDirection;
  page: number;
  view: ListView;
}

interface ListConfig {
  path: string;
  states: readonly string[];
  verdicts: readonly string[];
  types: readonly string[];
  /** The direction a column sorts in when it is first chosen. */
  sorts: Readonly<Record<string, SortDirection>>;
}

export const LISTS: Readonly<Record<ItemKind, ListConfig>> = {
  issue: {
    path: "/issues",
    states: ["open", "blocked", "closed", "all"],
    verdicts: [],
    types: [...ISSUE_TYPES, "none"],
    sorts: {
      id: "desc",
      title: "asc",
      state: "asc",
      commentCount: "desc",
      unresolvedCount: "desc",
      createdAt: "desc",
      updatedAt: "desc",
    },
  },
  proposal: {
    path: "/proposals",
    states: ["open", "draft", "merged", "closed", "all"],
    verdicts: ["approved", "changes_requested", "none"],
    types: [],
    sorts: {
      id: "desc",
      title: "asc",
      state: "asc",
      verdict: "asc",
      unresolvedCount: "desc",
      updatedAt: "desc",
    },
  },
};

const DEFAULT_QUERY: ListQuery = {
  state: "open",
  q: "",
  verdict: "",
  type: "",
  labels: [],
  sort: "id",
  dir: "desc",
  page: 1,
  view: "list",
};

export function parseListQuery(kind: ItemKind, search: string): ListQuery {
  const params = new URLSearchParams(search);
  const { states, verdicts, types, sorts } = LISTS[kind];
  const sort = oneOf(params.get("sort"), Object.keys(sorts), DEFAULT_QUERY.sort);
  return {
    state: oneOf(params.get("state"), states, DEFAULT_QUERY.state),
    q: params.get("q") ?? "",
    verdict: oneOf(params.get("verdict"), verdicts, ""),
    type: oneOf(params.get("type"), types, ""),
    labels: kind === "issue" ? params.getAll("label").filter((name) => name.trim() !== "") : [],
    sort,
    dir: parseDirection(params.get("dir")) ?? sorts[sort] ?? DEFAULT_QUERY.dir,
    page: parsePage(params.get("page")),
    view: kind === "issue" && params.get("view") === "tree" ? "tree" : "list",
  };
}

/** The list's URL; parts at their default are left out. */
export function listHref(kind: ItemKind, query: Partial<ListQuery>): string {
  const full = { ...DEFAULT_QUERY, ...query };
  const params = new URLSearchParams();
  if (full.state !== DEFAULT_QUERY.state) params.set("state", full.state);
  if (full.q) params.set("q", full.q);
  if (full.verdict) params.set("verdict", full.verdict);
  if (full.type) params.set("type", full.type);
  for (const label of full.labels) params.append("label", label);
  if (full.sort !== DEFAULT_QUERY.sort || full.dir !== DEFAULT_QUERY.dir) {
    params.set("sort", full.sort);
    params.set("dir", full.dir);
  }
  if (full.page > 1) params.set("page", String(full.page));
  if (full.view !== DEFAULT_QUERY.view) params.set("view", full.view);
  return params.size > 0 ? `${LISTS[kind].path}?${params}` : LISTS[kind].path;
}

export function listApiPath(kind: ItemKind, query: Partial<ListQuery>): string {
  const { state, q, verdict, type, labels, sort, dir, page, view } = { ...DEFAULT_QUERY, ...query };
  const params = new URLSearchParams({ kind, state, q, verdict, type, sort, dir });
  for (const label of labels) params.append("label", label);
  if (view === "tree") params.set("perPage", "all");
  else params.set("page", String(page));
  return `/api/items?${params}`;
}

/** The columns, with those that a list can sort by marked. */
export function markSortable<C extends { key: string }>(
  kind: ItemKind,
  columns: readonly C[],
): (C & { sortable: boolean })[] {
  return columns.map((column) => ({ ...column, sortable: column.key in LISTS[kind].sorts }));
}

/** Choosing the current column turns its order round. */
export function sortBy(kind: ItemKind, query: ListQuery, column: string): ListQuery {
  const dir =
    query.sort === column ? opposite(query.dir) : (LISTS[kind].sorts[column] ?? DEFAULT_QUERY.dir);
  return { ...query, sort: column, dir, page: 1 };
}

function opposite(dir: SortDirection): SortDirection {
  return dir === "asc" ? "desc" : "asc";
}

function oneOf(value: string | null, allowed: readonly string[], fallback: string): string {
  return value !== null && allowed.includes(value) ? value : fallback;
}

function parseDirection(value: string | null): SortDirection | undefined {
  return value === "asc" || value === "desc" ? value : undefined;
}

function parsePage(value: string | null): number {
  const page = Number(value);
  return Number.isSafeInteger(page) && page > 0 ? page : 1;
}
