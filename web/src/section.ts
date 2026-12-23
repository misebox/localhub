import { createSignal } from "solid-js";

/** The parts of a project that the project menu in the top bar links to. */
export type Section =
  | "Overview"
  | "Issues"
  | "Proposals"
  | "Branches"
  | "Docs"
  | "Scratch"
  | "Activity"
  | "Settings";

type ItemKind = "issue" | "proposal";

const [shownItemKind, setShownItemKind] = createSignal<ItemKind | null>(null);

/** Tells the top bar the kind of the item page that is open; null when it closes. */
export { setShownItemKind };

/** The section of a page of a project, from its path after "/projects/<name>". */
export function sectionOf(path: string, itemKind: ItemKind | null = shownItemKind()): Section {
  if (/^\/\d+(\/|$)/.test(path)) return itemKind === "proposal" ? "Proposals" : "Issues";
  if (path.startsWith("/issues")) return "Issues";
  if (path.startsWith("/proposals")) return "Proposals";
  if (/^\/(branches|commits|commit|tree|blob)(\/|$)/.test(path)) return "Branches";
  if (/^\/docs(\/|$)/.test(path)) return "Docs";
  if (/^\/scratch(\/|$)/.test(path)) return "Scratch";
  if (/^\/activity(\/|$)/.test(path)) return "Activity";
  if (/^\/settings(\/|$)/.test(path)) return "Settings";
  return "Overview";
}
