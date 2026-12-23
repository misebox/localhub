/** The parts of a project that the project menu in the top bar links to. */
export type Section =
  | "Overview"
  | "Issues"
  | "Proposals"
  | "Branches"
  | "Docs"
  | "Desk"
  | "Activity"
  | "Settings";

/** The section of a page of a project, from its path after "/projects/<name>". */
export function sectionOf(path: string): Section {
  if (/^\/issues(\/|$)/.test(path)) return "Issues";
  if (/^\/proposals(\/|$)/.test(path)) return "Proposals";
  if (/^\/(branches|commits|commit|tree|blob)(\/|$)/.test(path)) return "Branches";
  if (/^\/docs(\/|$)/.test(path)) return "Docs";
  if (/^\/desk(\/|$)/.test(path)) return "Desk";
  if (/^\/activity(\/|$)/.test(path)) return "Activity";
  if (/^\/settings(\/|$)/.test(path)) return "Settings";
  return "Overview";
}
