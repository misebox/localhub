import type { ItemKind } from "./api/types.ts";
import { to } from "./project.ts";

/** A path as a URL part. Slashes stay, as in branch names. */
export function encodePath(path: string): string {
  return path.split("/").map(encodeURIComponent).join("/");
}

/** A directory of a branch or commit in the current project; no path is its root. */
export function treeHref(ref: string, path = ""): string {
  return to(`/tree/${encodePath(path === "" ? ref : `${ref}/${path}`)}`);
}

export function blobHref(ref: string, path: string, line?: number | null): string {
  return to(`/blob/${encodePath(`${ref}/${path}`)}${line ? `#L${line}` : ""}`);
}

export function commitsHref(ref: string): string {
  return to(`/commits/${encodePath(ref)}`);
}

export function commitHref(hash: string): string {
  return to(`/commit/${hash}`);
}

/** The page of an issue or a proposal in a project, or of a comment on it: "/issues/3". */
export function itemPath(kind: ItemKind, id: number, rest = ""): string {
  return `/${kind}s/${id}${rest}`;
}

/** The item in the API, or what is under it: "/api/issues/3/revisions". */
export function itemApiPath(kind: ItemKind, id: number, rest = ""): string {
  return `/api${itemPath(kind, id, rest)}`;
}

/** The page of an item in the current project. */
export function itemHref(kind: ItemKind, id: number, rest = ""): string {
  return to(itemPath(kind, id, rest));
}
