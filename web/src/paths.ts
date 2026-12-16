/** A path as a URL part. Slashes stay, as in branch names. */
export function encodePath(path: string): string {
  return path.split("/").map(encodeURIComponent).join("/");
}

/** A directory of a branch or commit; no path is its root. */
export function treeHref(ref: string, path = ""): string {
  return `/tree/${encodePath(path === "" ? ref : `${ref}/${path}`)}`;
}

export function blobHref(ref: string, path: string, line?: number | null): string {
  return `/blob/${encodePath(`${ref}/${path}`)}${line ? `#L${line}` : ""}`;
}

export function commitsHref(ref: string): string {
  return `/commits/${encodePath(ref)}`;
}
