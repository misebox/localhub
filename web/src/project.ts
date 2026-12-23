/** The project whose pages are shown: pages are under "/projects/<name>", its API under "/api/projects/<name>". */

const GLOBAL_API = [
  "/api/revision",
  "/api/projects",
  "/api/global-settings",
  "/api/update",
  "/api/activity",
];

let location: { readonly pathname: string } = { pathname: "/" };

/** Makes the router's location, which tracks changes, the one read. Called once by the app. */
export function followLocation(routerLocation: { readonly pathname: string }): void {
  location = routerLocation;
}

/** The URL form of the current project's name; "" on the dashboard and the global pages. */
export function currentProject(): string {
  return projectOf(location.pathname);
}

export function projectOf(pathname: string): string {
  const match = /^\/projects\/([^/]+)/.exec(pathname);
  return match?.[1] ?? "";
}

/** A page of the current project: "/issues" is "/projects/<name>/issues". */
export function to(path: string): string {
  return projectPath(currentProject(), path);
}

/** A page of a project: "/" is its overview. */
export function projectPath(project: string, path = "/"): string {
  return `/projects/${project}${path}`;
}

/** The API of the current project for "/api/..."; the API of all projects stays as it is. */
export function apiPath(path: string): string {
  const pathname = path.split("?")[0] ?? path;
  if (GLOBAL_API.includes(pathname) || path.startsWith("/api/projects/")) return path;
  return path.replace(/^\/api\//, `/api/projects/${currentProject()}/`);
}
