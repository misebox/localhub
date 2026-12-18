/** The browser tab's title: "LH: <repository> - <page>", with what is known so far. */
export function titleOf(repository: string, page: string): string {
  const parts = [repository, page].filter((part) => part !== "");
  return parts.length === 0 ? "LH" : `LH: ${parts.join(" - ")}`;
}

let repositoryName = "";
let pageName = "";

export function setRepositoryName(name: string): void {
  repositoryName = name;
  document.title = titleOf(repositoryName, pageName);
}

export function setPageName(name: string): void {
  pageName = name;
  document.title = titleOf(repositoryName, pageName);
}
