import type { LabelEntry } from "../api/types.ts";

/** The most labels a picker lists. */
const SHOWN = 8;

export interface FoundLabels {
  labels: LabelEntry[];
  /** The name to make a label of, if none has it. */
  newName: string | null;
}

/** Labels whose name has `query`, besides `excluded`; and the name to make a new one of. */
export function findLabels(
  all: readonly LabelEntry[],
  query: string,
  excluded: readonly string[],
  maxName: number,
): FoundLabels {
  const name = query.trim();
  const key = name.toLowerCase();
  const isExcluded = (other: string) => excluded.some((one) => sameName(one, other));
  const labels = all
    .filter((label) => !isExcluded(label.name) && label.name.toLowerCase().includes(key))
    .slice(0, SHOWN);
  const isTaken = isExcluded(name) || all.some((label) => sameName(label.name, name));
  const isValid = name !== "" && [...name].length <= maxName && !/\p{Cc}/u.test(name);
  return { labels, newName: isValid && !isTaken ? name : null };
}

/** Names are the same in any case, as the server sees them. */
export function sameName(a: string, b: string): boolean {
  return a.trim().toLowerCase() === b.trim().toLowerCase();
}
