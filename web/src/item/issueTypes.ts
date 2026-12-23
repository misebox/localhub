import { ISSUE_TYPES, type IssueType } from "../api/types.ts";

/** What each type is for, as a hint where it is chosen. */
export const ISSUE_TYPE_HINTS: Readonly<Record<IssueType, string>> = {
  bug: "Something does not work as it should; finding the cause too",
  feature: "New or changed behavior, including making it faster",
  refactor: "A change of the code that keeps the behavior",
  docs: "Writing down what was decided",
  design: "Deciding how to do something",
  test: "Adding or fixing tests",
  chore: "Dependencies, CI, build scripts, the environment",
  research: "Gathering information",
  appearance: "Only how it looks changes, not what it does",
};

/** For a select: no type first. */
export const ISSUE_TYPE_OPTIONS = [
  { value: "", label: "No type" },
  ...ISSUE_TYPES.map((type) => ({ value: type, label: type })),
];

export function parseIssueType(value: string): IssueType | null {
  return ISSUE_TYPES.find((type) => type === value) ?? null;
}
