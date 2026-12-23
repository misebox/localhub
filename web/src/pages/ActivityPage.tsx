import { createSignal, Loading, onCleanup, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { ActivityEntry } from "../api/types.ts";
import { PageTitle } from "../components/PageTitle.tsx";
import { formatSecond } from "../format.ts";
import { currentProject, projectPath } from "../project.ts";
import { timeZone } from "../timeZone.ts";
import { EmptyState, Skeleton, Table, type Column } from "../ui";

/** How often the entries are read again: a failed request changes no data. */
const POLL_MS = 2000;

/** The requests of all projects that changed something or failed, newest first. */
export function GlobalActivityPage() {
  return <Activity path={() => "/api/activity"} isGlobal />;
}

/** Those of the open project. */
export function ProjectActivityPage() {
  return <Activity path={() => `/api/projects/${currentProject()}/activity`} isGlobal={false} />;
}

function Activity(props: { path: () => string; isGlobal: boolean }) {
  const [tick, setTick] = createSignal(0);
  const list = createRemote<{ entries: ActivityEntry[] }>(() => `${props.path()}?read=${tick()}`);
  const timer = setInterval(() => {
    if (!document.hidden) setTick((n) => n + 1);
  }, POLL_MS);
  onCleanup(() => clearInterval(timer));
  const isGlobal = () => props.isGlobal;
  const columns = (): Column<ActivityEntry>[] => [
    {
      key: "at",
      header: "Time",
      nowrap: true,
      render: (_, entry) => <time datetime={entry.at}>{formatSecond(entry.at, timeZone())}</time>,
    },
    ...(isGlobal()
      ? [
          {
            key: "project",
            header: "Project",
            nowrap: true,
            render: (_: unknown, entry: ActivityEntry) => (
              <Show when={entry.project}>
                {(project) => <a href={projectPath(project())}>{project()}</a>}
              </Show>
            ),
          },
        ]
      : []),
    { key: "method", header: "Method", nowrap: true },
    {
      key: "path",
      header: "Path",
      render: (_, entry) => <code>{shownPath(entry, isGlobal())}</code>,
    },
    {
      key: "status",
      header: "Status",
      align: "end",
      render: (_, entry) => (
        <span class={{ "is-failed": entry.status >= 400 }}>{entry.status}</span>
      ),
    },
    { key: "ms", header: "Time taken", align: "end", nowrap: true, render: (_, e) => `${e.ms} ms` },
  ];
  return (
    <>
      <PageTitle text="Activity" />
      <p class="muted">
        Requests that changed something or failed, newest first. They are kept until lh serve stops.
      </p>
      <Loading fallback={<Skeleton height="12rem" />}>
        <Show
          when={list().entries.length > 0}
          fallback={<EmptyState title="Nothing logged since lh serve started." />}
        >
          <Table aria-label="Activity" class="activity" columns={columns()} data={list().entries} />
        </Show>
      </Loading>
    </>
  );
}

/** On a project's page, the path after "/api/projects/<name>". */
export function shownPath(entry: ActivityEntry, isGlobal: boolean): string {
  if (isGlobal || entry.project === null) return entry.path;
  return entry.path.replace(/^\/api\/projects\/[^/]+/, "") || "/";
}
