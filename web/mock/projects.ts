import type {
  ActivityEntry,
  CleanResult,
  GlobalSettings,
  IssueSummary,
  ItemList,
  ProjectSize,
  ProjectSummary,
  ProposalSummary,
  Registration,
  UpdateResult,
  UpdateStatus,
} from "../src/api/types.ts";
import { createMockApi } from "./api.ts";
import { RequestError } from "./errors.ts";

type Handle = (request: Request) => Promise<Response>;

/** The lh that a new lh serve would run: newer than the one that answers. */
const INSTALLED_VERSION = "0.7.0";

interface ProjectRecord {
  name: string;
  path: string;
  isVisible: boolean;
  /** The version of lh that wrote its files; null if its folder is gone. */
  version: string | null;
  size: ProjectSize;
  handle: Handle;
}

const CONFIG_PATH = "/home/user/.config/localhub/config.json";

const MISSING_PROBLEM = "its folder is not found";

/** The whole API of `lh serve` with two projects and one whose folder is gone: the API of all projects, and each project's under "/api/projects/<name>/". */
export function createMockServer(): Handle {
  const projects: ProjectRecord[] = [
    {
      name: "example",
      path: "/home/user/work/example",
      isVisible: true,
      version: INSTALLED_VERSION,
      size: { localhubBytes: 24_300_000, worktreeBytes: 1_230_000_000, cacheBytes: 310_000_000 },
      handle: createMockApi(),
    },
    {
      name: "my.app",
      path: "/home/user/work/my.app",
      isVisible: true,
      version: "0.6.4",
      size: { localhubBytes: 3_100_000, worktreeBytes: 0, cacheBytes: 0 },
      handle: createMockApi({ name: "my.app" }),
    },
    {
      name: "old-app",
      path: "/home/user/work/old-app",
      isVisible: true,
      version: null,
      size: { localhubBytes: 0, worktreeBytes: 0, cacheBytes: 0 },
      handle: async () => {
        const error = { code: "project_unavailable", message: MISSING_PROBLEM };
        return Response.json({ error }, { status: 409 });
      },
    },
  ];
  let serveVersion = "0.6.5";
  const settings = { port: 10641, strictPort: false, timeZone: "", maxRuns: 0, defaultMaxRuns: 4 };
  let revision = 1;
  const activity = sampleActivity();

  const find = (urlName: string): ProjectRecord => {
    const project = projects.find((p) => urlNameOf(p.name).toLowerCase() === urlName.toLowerCase());
    if (!project) throw new RequestError(404, "not_found", `there is no project ${urlName}`);
    return project;
  };

  async function viewProject(project: ProjectRecord): Promise<ProjectSummary> {
    if (project.version === null) {
      return {
        name: project.name,
        urlName: urlNameOf(project.name),
        path: project.path,
        repositoryName: null,
        isVisible: project.isVisible,
        openIssues: 0,
        openProposals: 0,
        lastActivityAt: null,
        problem: MISSING_PROBLEM,
        isMissing: true,
        version: null,
      };
    }
    const read = async <T>(path: string): Promise<T> =>
      (await (await project.handle(new Request(`http://localhost/api/${path}`))).json()) as T;
    const repository = await read<{ name: string }>("repository");
    const issues = await read<ItemList<IssueSummary>>("items?kind=issue&state=open");
    const proposals = await read<ItemList<ProposalSummary>>("items?kind=proposal&state=open");
    const latest = await read<ItemList<IssueSummary>>(
      "items?kind=issue&state=all&sort=updatedAt&dir=desc&perPage=1",
    );
    return {
      name: project.name,
      urlName: urlNameOf(project.name),
      path: project.path,
      repositoryName: repository.name,
      isVisible: project.isVisible,
      openIssues: issues.total,
      openProposals: proposals.total,
      lastActivityAt: latest.items[0]?.updatedAt ?? null,
      problem: null,
      isMissing: false,
      version: project.version,
    };
  }

  function viewUpdate(): Response {
    const outdated = projects
      .filter((p) => p.version !== null && p.version !== INSTALLED_VERSION)
      .map((p) => p.name);
    return Response.json({
      version: serveVersion,
      installedVersion: INSTALLED_VERSION,
      path: "/home/user/.local/bin/lh",
      outdated,
      restarts: serveVersion !== INSTALLED_VERSION,
    } satisfies UpdateStatus);
  }

  /** `lh update` in all projects, or in the one; lh serve starts again if it is older. */
  function update(body: { project?: string }): Response {
    const updated = body.project === undefined ? projects : [find(body.project)];
    for (const project of updated) {
      if (project.version !== null) project.version = INSTALLED_VERSION;
    }
    const restarts = serveVersion !== INSTALLED_VERSION;
    serveVersion = INSTALLED_VERSION;
    revision += 1;
    return Response.json({ restarts, failures: [] } satisfies UpdateResult);
  }

  async function listProjects(): Promise<Response> {
    const list = await Promise.all(projects.map(viewProject));
    list.sort((a, b) => (b.lastActivityAt ?? "").localeCompare(a.lastActivityAt ?? ""));
    return Response.json({ projects: list });
  }

  /** Run worktrees keep a tenth of their files, which git tracks. */
  function clean(urlName: string, body: { cache?: boolean }): Response {
    const project = find(urlName);
    const { worktreeBytes, cacheBytes } = project.size;
    const kept = Math.round(worktreeBytes / 10);
    const cleaned = [{ path: ".localhub/worktrees/run-1", freedBytes: worktreeBytes - kept }];
    if (body.cache) cleaned.push({ path: ".localhub/cache", freedBytes: cacheBytes });
    project.size = {
      ...project.size,
      worktreeBytes: kept,
      cacheBytes: body.cache ? 0 : cacheBytes,
    };
    const freedBytes = cleaned.reduce((total, entry) => total + entry.freedBytes, 0);
    return Response.json({ cleaned, busy: [], failed: [], freedBytes } satisfies CleanResult);
  }

  function changeRegistration(urlName: string, body: Partial<Registration>): Response {
    const project = find(urlName);
    if (body.name !== undefined) {
      if (!/^[^\s\p{Cc}]{1,64}$/u.test(body.name)) {
        throw new RequestError(
          400,
          "invalid_request",
          "the name has a space or a control character",
        );
      }
      const clash = projects.find(
        (p) =>
          p !== project &&
          urlNameOf(p.name).toLowerCase() === urlNameOf(body.name ?? "").toLowerCase(),
      );
      if (clash) {
        throw new RequestError(
          409,
          "name_taken",
          `the project ${clash.name} has the same name in URLs`,
        );
      }
      project.name = body.name;
    }
    if (body.isVisible !== undefined) project.isVisible = body.isVisible;
    revision++;
    return Response.json({
      name: project.name,
      urlName: urlNameOf(project.name),
      isVisible: project.isVisible,
    } satisfies Registration);
  }

  function removeRegistration(urlName: string): Promise<Response> {
    const project = find(urlName);
    if (project.version !== null) {
      const message = "its folder exists: run `lh uninstall` in it";
      throw new RequestError(409, "invalid_state", message);
    }
    projects.splice(projects.indexOf(project), 1);
    revision++;
    return listProjects();
  }

  function viewSettings(): Response {
    return Response.json({ ...settings, path: CONFIG_PATH } satisfies GlobalSettings);
  }

  function changeSettings(body: Partial<GlobalSettings>): Response {
    if (body.port !== undefined) {
      if (!Number.isInteger(body.port) || body.port < 1 || body.port > 65535) {
        throw new RequestError(400, "invalid_request", "the port must be 1 to 65535");
      }
      settings.port = body.port;
    }
    if (body.strictPort !== undefined) settings.strictPort = body.strictPort;
    if (body.maxRuns !== undefined) {
      if (!Number.isInteger(body.maxRuns) || body.maxRuns < 0 || body.maxRuns > 256) {
        const message = "max_runs must be 0 to 256; 0 is half the CPU cores";
        throw new RequestError(400, "invalid_request", message);
      }
      settings.maxRuns = body.maxRuns;
    }
    if (body.timeZone !== undefined) {
      if (!/^(?!\/)(?!.*\.\.)[A-Za-z0-9_+\-/]{0,64}$/.test(body.timeZone)) {
        throw new RequestError(
          400,
          "invalid_request",
          "the time zone must be an IANA name such as Asia/Tokyo, or empty",
        );
      }
      settings.timeZone = body.timeZone;
    }
    revision++;
    return viewSettings();
  }

  async function revisionOfAll(): Promise<Response> {
    const parts = await Promise.all(
      projects.map(async (p) => {
        const answer = await p.handle(new Request("http://localhost/api/revision"));
        return ((await answer.json()) as { revision: string }).revision;
      }),
    );
    return Response.json({ revision: [revision, ...parts].join("/") });
  }

  /** The project's answer, with paths on the site under its pages, as lh serve gives them. */
  async function forward(
    project: ProjectRecord,
    request: Request,
    path: string,
  ): Promise<Response> {
    const url = new URL(request.url);
    const init: RequestInit = { method: request.method, headers: request.headers };
    if (request.method !== "GET" && request.method !== "HEAD")
      init.body = await request.arrayBuffer();
    const answer = await project.handle(new Request(`http://localhost${path}${url.search}`, init));
    if (!answer.headers.get("Content-Type")?.includes("application/json")) return answer;
    const base = `/projects/${urlNameOf(project.name)}`;
    const text = (await answer.text())
      .replaceAll('href=\\"/', `href=\\"${base}/`)
      .replaceAll('src=\\"/files/', `src=\\"${base}/files/`)
      .replaceAll('"url":"/files/', `"url":"${base}/files/`);
    return new Response(text, { status: answer.status, headers: answer.headers });
  }

  async function route(request: Request): Promise<Response> {
    const { pathname } = new URL(request.url);
    const method = request.method;
    if (pathname === "/api/revision") return revisionOfAll();
    if (pathname === "/api/projects" && method === "GET") return listProjects();
    if (pathname === "/api/update" && method === "GET") return viewUpdate();
    if (pathname === "/api/activity" && method === "GET")
      return Response.json({ entries: activity });
    if (pathname === "/api/update" && method === "POST") {
      const text = await request.text();
      return update(text === "" ? {} : (JSON.parse(text) as { project?: string }));
    }
    if (pathname === "/api/global-settings") {
      if (method === "GET") return viewSettings();
      if (method === "PATCH")
        return changeSettings((await request.json()) as Partial<GlobalSettings>);
    }
    const api = /^\/api\/projects\/([^/]+)(\/.*)$/.exec(pathname);
    if (api?.[1] && api[2]) {
      if (api[2] === "/registration" && method === "PATCH") {
        return changeRegistration(api[1], (await request.json()) as Partial<Registration>);
      }
      if (api[2] === "/registration" && method === "DELETE") return removeRegistration(api[1]);
      if (api[2] === "/size" && method === "GET") return Response.json(find(api[1]).size);
      if (api[2] === "/activity" && method === "GET") {
        const entries = activity.filter((entry) => entry.project === api[1]);
        return Response.json({ entries });
      }
      if (api[2] === "/clean" && method === "POST") {
        return clean(api[1], (await request.json()) as { cache?: boolean });
      }
      return forward(find(api[1]), request, `/api${api[2]}`);
    }
    const file = /^\/projects\/([^/]+)(\/files\/.*)$/.exec(pathname);
    if (file?.[1] && file[2]) return forward(find(file[1]), request, file[2]);
    throw new RequestError(404, "not_found", `No such page: ${pathname}`);
  }

  async function routeOrRefuse(request: Request): Promise<Response> {
    try {
      return await route(request);
    } catch (error) {
      if (!(error instanceof RequestError)) throw error;
      const { code, message } = error;
      return Response.json({ error: { code, message } }, { status: error.status });
    }
  }

  return async (request) => {
    const started = Date.now();
    const response = await routeOrRefuse(request);
    const isRead = request.method === "GET" || request.method === "HEAD";
    if (!isRead || response.status >= 400) {
      const { pathname } = new URL(request.url);
      activity.unshift({
        at: utcBefore(0),
        method: request.method,
        path: pathname.startsWith("/auth/") ? "/auth/…" : pathname,
        status: response.status,
        ms: Date.now() - started,
        project: projectOfPath(pathname),
      });
    }
    return response;
  };
}

/** What lh serve has logged since it started, newest first. */
function sampleActivity(): ActivityEntry[] {
  return [
    {
      at: utcBefore(2),
      method: "PUT",
      path: "/api/projects/example/items/3/state",
      status: 200,
      ms: 8,
      project: "example",
    },
    {
      at: utcBefore(5),
      method: "POST",
      path: "/api/projects/example/items/3/comments",
      status: 201,
      ms: 12,
      project: "example",
    },
    {
      at: utcBefore(9),
      method: "GET",
      path: "/api/projects/my-app/items/99",
      status: 404,
      ms: 1,
      project: "my-app",
    },
    {
      at: utcBefore(14),
      method: "PATCH",
      path: "/api/global-settings",
      status: 200,
      ms: 3,
      project: null,
    },
  ];
}

/** The time `minutes` ago as "2026-01-31T09:15:00Z". */
function utcBefore(minutes: number): string {
  return new Date(Date.now() - minutes * 60_000).toISOString().replace(/\.\d+Z$/, "Z");
}

/** The URL name in "/api/projects/<name>/..." or "/projects/<name>/...". */
function projectOfPath(path: string): string | null {
  return /^(?:\/api)?\/projects\/([^/]+)/.exec(path)?.[1] ?? null;
}

/** The name in URLs: "my.app" is "my-app". */
export function urlNameOf(name: string): string {
  return name.replace(/[^A-Za-z0-9_-]/g, "-");
}
