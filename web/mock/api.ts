import type { IssueSummary, ProposalSummary } from "../src/api/types.ts";
import { ITEMS } from "./data.ts";

type Item = IssueSummary | ProposalSummary;
interface Reply {
  status: number;
  body: unknown;
}

const DEFAULT_PER_PAGE = 50;
const ACTIVE_STATES: readonly string[] = ["open", "blocked", "draft"];

export function handleApi(method: string, url: URL): Reply {
  if (method === "GET") {
    switch (url.pathname) {
      case "/api/repository":
        return ok({ name: "example", baseBranch: "main", userName: "user" });
      case "/api/revision":
        return ok({ revision: "1" });
      case "/api/items":
        return ok(listItems(url.searchParams));
    }
  }
  return {
    status: 404,
    body: { error: { code: "not_found", message: `No such page: ${url.pathname}`, details: [] } },
  };
}

function ok(body: unknown): Reply {
  return { status: 200, body };
}

function listItems(params: URLSearchParams) {
  const state = params.get("state") ?? "all";
  const page = Number(params.get("page") ?? 1);
  const perPage = Number(params.get("perPage") ?? DEFAULT_PER_PAGE);

  const matching = ITEMS.filter(
    (item) =>
      item.kind === params.get("kind") &&
      item.title.toLowerCase().includes((params.get("q") ?? "").toLowerCase()) &&
      hasVerdict(item, params.get("verdict") ?? ""),
  );
  const inState = matching.filter((item) => isInState(item, state));
  const sorted = sortItems(inState, params.get("sort") ?? "id", params.get("dir") === "asc");
  return {
    items: sorted.slice((page - 1) * perPage, page * perPage),
    page,
    perPage,
    total: inState.length,
    counts: countStates(matching),
  };
}

function hasVerdict(item: Item, verdict: string): boolean {
  if (verdict === "" || item.kind === "issue") return true;
  return (item.verdict ?? "none") === verdict;
}

function isInState(item: Item, state: string): boolean {
  if (state === "all") return true;
  if (state === "active") return ACTIVE_STATES.includes(item.state);
  return item.state === state;
}

function countStates(items: readonly Item[]): Record<string, number> {
  const counts: Record<string, number> = { all: items.length };
  for (const { state } of items) counts[state] = (counts[state] ?? 0) + 1;
  return counts;
}

/** Equal items stay newest first; items without a value go last either way. */
function sortItems(items: readonly Item[], column: string, isAscending: boolean): Item[] {
  const valueOf = (item: Item) => Object.entries(item).find(([key]) => key === column)?.[1];
  const sign = isAscending ? 1 : -1;
  return items
    .toSorted((a, b) => b.id - a.id)
    .toSorted((a, b) => {
      const [x, y] = [valueOf(a) ?? null, valueOf(b) ?? null];
      if (x === null || y === null) return Number(x === null) - Number(y === null);
      return sign * compare(x, y);
    });
}

function compare(a: unknown, b: unknown): number {
  if (typeof a === "number" && typeof b === "number") return a - b;
  return String(a).localeCompare(String(b), "en", { sensitivity: "base" });
}
