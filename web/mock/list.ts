import type { IssueSummary, ProposalSummary } from "../src/api/types.ts";

type Summary = IssueSummary | ProposalSummary;

const DEFAULT_PER_PAGE = 50;
const FINISHED_STATES: readonly string[] = ["closed", "merged"];

export function listItems(items: readonly Summary[], params: URLSearchParams) {
  const state = params.get("state") ?? "all";
  const page = Number(params.get("page") ?? 1);
  const wantedPerPage = params.get("perPage") ?? DEFAULT_PER_PAGE;
  const perPage = wantedPerPage === "all" ? Math.max(items.length, 1) : Number(wantedPerPage);

  const matching = items.filter(
    (item) =>
      item.kind === params.get("kind") &&
      item.title.toLowerCase().includes((params.get("q") ?? "").toLowerCase()) &&
      hasVerdict(item, params.get("verdict") ?? "") &&
      hasType(item, params.get("type") ?? "") &&
      hasLabels(item, params.getAll("label")),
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

function hasVerdict(item: Summary, verdict: string): boolean {
  if (verdict === "" || item.kind === "issue") return true;
  return (item.verdict ?? "none") === verdict;
}

function hasType(item: Summary, type: string): boolean {
  if (type === "" || item.kind === "proposal") return true;
  return (item.issueType ?? "none") === type;
}

/** Every one of `names`, in any case. */
function hasLabels(item: Summary, names: readonly string[]): boolean {
  if (item.kind === "proposal") return true;
  return names.every((name) =>
    item.labels.some((label) => label.name.toLowerCase() === name.trim().toLowerCase()),
  );
}

function isInState(item: Summary, state: string): boolean {
  if (state === "all") return true;
  if (state === "active") return !FINISHED_STATES.includes(item.state);
  return item.state === state;
}

function countStates(items: readonly Summary[]): Record<string, number> {
  const counts: Record<string, number> = { all: items.length };
  for (const { state } of items) counts[state] = (counts[state] ?? 0) + 1;
  return counts;
}

/** Equal items stay newest first; items without a value go last either way. */
function sortItems(items: readonly Summary[], column: string, isAscending: boolean): Summary[] {
  const valueOf = (item: Summary) => Object.entries(item).find(([key]) => key === column)?.[1];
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
