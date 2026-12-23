import type { JSX } from "@solidjs/web";
import {
  createMemo,
  createSignal,
  Errored,
  For,
  Loading,
  refresh,
  Show,
  useContext,
  type Accessor,
} from "solid-js";
import { getJson, sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import { RevisionContext } from "../api/revision.ts";
import type {
  CleanResult,
  ProjectSize,
  ProjectSummary,
  Registration,
  UpdateResult,
  UpdateStatus,
} from "../api/types.ts";
import { Age } from "../components/Age.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { formatBytes, formatCount } from "../format.ts";
import { createTask } from "../item/createTask.ts";
import { projectPath } from "../project.ts";
import { Button, Checkbox, EmptyState, Skeleton } from "../ui";

/** How often it asks whether lh serve is back after it starts again. */
const RESTART_POLL_MS = 500;
/** How long it waits for lh serve to come back. */
const RESTART_TIMEOUT_MS = 30_000;

/** A card for each registered project, the last active first. */
export function DashboardPage() {
  const list = createRemote<{ projects: ProjectSummary[] }>(() => "/api/projects");
  const status = createRemote<UpdateStatus>(() => "/api/update");
  const [showsHidden, setShowsHidden] = createSignal(false);
  const shown = () => list().projects.filter((project) => showsHidden() || project.isVisible);
  const hiddenCount = () => list().projects.filter((project) => !project.isVisible).length;
  return (
    <>
      <div class="title-bar">
        <PageTitle text="Dashboard" />
        <div class="title-actions">
          <a href="/activity">Activity</a>
          <Loading>
            <Show when={hiddenCount() > 0}>
              <Checkbox
                label={`Show hidden (${hiddenCount()})`}
                checked={showsHidden()}
                onChange={setShowsHidden}
              />
            </Show>
          </Loading>
          <Loading>
            <UpdateControl status={status()} />
          </Loading>
        </div>
      </div>
      <Loading fallback={<Skeleton height="12rem" />}>
        <Show
          when={shown().length > 0}
          fallback={
            <EmptyState
              title="No projects"
              description="Run lh init or lh update in a repository to show it here."
            />
          }
        >
          <ul class="project-cards">
            <For each={shown()} keyed={(project) => project.urlName}>
              {(project) => <ProjectCard project={project()} status={status()} />}
            </For>
          </ul>
        </Show>
      </Loading>
    </>
  );
}

/**
 * Runs `lh update` in the outdated projects, or in the one, with the installed lh.
 * If lh serve starts again, waits for it and reads the page again.
 */
async function runUpdate(urlName?: string): Promise<UpdateResult> {
  const body = urlName === undefined ? undefined : { project: urlName };
  const result = await sendJson<UpdateResult>("POST", "/api/update", body);
  if (result.restarts) {
    await waitForRestart();
    location.reload();
  }
  return result;
}

/** What lh serve does after the update. */
function afterUpdate(status: UpdateStatus): string {
  return status.restarts ? `, then restarts lh serve with lh ${status.installedVersion}` : "";
}

/**
 * The version of lh serve, and the Update all button: `lh update` in the
 * projects with an older .localhub/, then lh serve again if the installed lh is newer.
 */
function UpdateControl(props: { status: UpdateStatus }) {
  const task = createTask();
  const [failures, setFailures] = createSignal<UpdateResult["failures"]>([]);
  const installed = () => props.status.installedVersion;
  const count = () => props.status.outdated.length;
  const isNeeded = () => props.status.restarts || count() > 0;
  const title = () => {
    if (installed() === null) return `Cannot run the installed lh at ${props.status.path}`;
    if (!isNeeded()) return "Everything is up to date";
    if (count() === 0) return `Restarts lh serve with lh ${installed()}`;
    return `Runs lh update in ${formatCount(count(), "project")}${afterUpdate(props.status)}`;
  };
  const update = () =>
    void task.run(async () => {
      setFailures([]);
      setFailures((await runUpdate()).failures);
    });
  return (
    <div class="update-control">
      <span class="muted">
        lh {props.status.version}
        <Show when={installed() !== null && installed() !== props.status.version}>
          ; lh {installed()} is installed
        </Show>
      </span>
      <Button
        size="sm"
        loading={task.isBusy()}
        disabled={!isNeeded() || installed() === null}
        title={title()}
        onClick={update}
      >
        {props.status.restarts ? `Update all to lh ${installed()}` : "Update all"}
      </Button>
      <Show when={task.isBusy() && props.status.restarts}>
        <span class="muted" role="status">
          Updating, then restarting lh serve
        </span>
      </Show>
      <ErrorText message={task.error()} />
      <For each={failures()} keyed={false}>
        {(failure) => (
          <div class="update-failure">
            <p class="problem">lh update failed in {failure().name}; lh serve was not restarted.</p>
            <pre>{failure().output}</pre>
          </div>
        )}
      </For>
    </div>
  );
}

/** Waits until lh serve answers again after it starts again. */
async function waitForRestart(): Promise<void> {
  const deadline = Date.now() + RESTART_TIMEOUT_MS;
  while (Date.now() < deadline) {
    await new Promise((resolve) => setTimeout(resolve, RESTART_POLL_MS));
    const answer = await fetch("/api/update").catch(() => null);
    if (answer?.ok) return;
  }
  throw new Error("lh serve did not come back; start it again with lh serve");
}

function ProjectCard(props: { project: ProjectSummary; status: UpdateStatus }) {
  const task = createTask();
  const updateTask = createTask();
  const [failure, setFailure] = createSignal<string | null>(null);
  const isOutdated = () => props.status.outdated.includes(props.project.name);
  const update = () =>
    void updateTask.run(async () => {
      setFailure(null);
      const result = await runUpdate(props.project.urlName);
      setFailure(result.failures[0]?.output ?? null);
    });
  const setVisible = (isVisible: boolean) =>
    void task.run(() =>
      sendJson<Registration>("PATCH", `/api/projects/${props.project.urlName}/registration`, {
        isVisible,
      }),
    );
  // Read apart from the list, since it takes a while in big projects.
  const revision = useContext(RevisionContext);
  const size = createMemo(() => {
    revision();
    return getJson<ProjectSize>(`/api/projects/${props.project.urlName}/size`);
  });
  const cleanTask = createTask();
  const clean = () =>
    void cleanTask.run(async () => {
      const path = `/api/projects/${props.project.urlName}/clean`;
      await sendJson<CleanResult>("POST", path, { cache: false });
      refresh(size);
    });
  return (
    <li class={{ "project-card": true, "is-hidden": !props.project.isVisible }}>
      <h2>
        <a href={projectPath(props.project.urlName)}>{props.project.name}</a>
      </h2>
      <Show
        when={props.project.repositoryName !== props.project.name && props.project.repositoryName}
      >
        {(name) => <p class="muted">{name()}</p>}
      </Show>
      <Show
        when={props.project.problem}
        fallback={
          <p class="project-activity">
            <ItemCount count={props.project.openIssues} noun="open issue" icon={<IssueIcon />} />
            <ItemCount
              count={props.project.openProposals}
              noun="open proposal"
              icon={<ProposalIcon />}
            />
            <Show when={props.project.lastActivityAt}>
              {(at) => (
                <span class="muted">
                  <Age at={at()} />
                </span>
              )}
            </Show>
          </p>
        }
      >
        {(problem) => <p class="problem">{problem()}</p>}
      </Show>
      <p class="muted path">{props.project.path}</p>
      <Show when={props.project.version !== null}>
        <LocalhubLine
          size={size}
          version={props.project.version ?? ""}
          olderThan={isOutdated() ? props.status.installedVersion : null}
        />
      </Show>
      <div class="card-actions">
        <Show when={isOutdated() && props.status.installedVersion !== null}>
          <Button
            size="sm"
            loading={updateTask.isBusy()}
            title={`Runs lh update in this project${afterUpdate(props.status)}`}
            onClick={update}
          >
            Update .localhub/
          </Button>
        </Show>
        <Show when={props.project.version !== null}>
          <Errored fallback={null}>
            <Loading>
              <Show when={size().worktreeBytes > 0}>
                <Button
                  size="sm"
                  loading={cleanTask.isBusy()}
                  title="Removes files git ignores from idle run worktrees"
                  onClick={clean}
                >
                  Clean
                </Button>
              </Show>
            </Loading>
          </Errored>
        </Show>
        <Button
          size="sm"
          variant="ghost"
          disabled={task.isBusy()}
          onClick={() => setVisible(!props.project.isVisible)}
        >
          {props.project.isVisible ? "Hide" : "Unhide"}
        </Button>
      </div>
      <ErrorText message={task.error() ?? updateTask.error() ?? cleanTask.error()} />
      <Show when={failure()}>
        {(output) => (
          <div class="update-failure">
            <p class="problem">lh update failed.</p>
            <pre>{output()}</pre>
          </div>
        )}
      </Show>
    </li>
  );
}

function ItemCount(props: { count: number; noun: string; icon: JSX.Element }) {
  const label = () => formatCount(props.count, props.noun);
  return (
    <span
      class={{ "item-count": true, "is-zero": props.count === 0 }}
      title={label()}
      aria-label={label()}
    >
      {props.icon}
      {props.count}
    </span>
  );
}

/**
 * The lh version that last brought .localhub/ up to date, and the size of its
 * files, its worktrees and its cache.
 */
function LocalhubLine(props: {
  size: Accessor<ProjectSize>;
  version: string;
  olderThan: string | null;
}) {
  return (
    <>
      <p class="muted localhub-line">
        <span class="path">.localhub/</span>
        <span title="The lh version that last brought .localhub/ up to date">
          {props.version === "" ? "no lh version" : `lh ${props.version}`}
        </span>
        <Errored fallback={null}>
          <Loading>
            <span>{formatBytes(props.size().localhubBytes)}</span>
          </Loading>
        </Errored>
        <Show when={props.olderThan}>
          {(installed) => (
            <span class="tag" title={`Older than the installed lh ${installed()}`}>
              needs update
            </span>
          )}
        </Show>
      </p>
      <Errored fallback={null}>
        <Loading>
          <Show when={props.size().worktreeBytes > 0 || props.size().cacheBytes > 0}>
            <p class="muted localhub-line">
              <Show when={props.size().worktreeBytes > 0}>
                <span>worktrees {formatBytes(props.size().worktreeBytes)}</span>
              </Show>
              <Show when={props.size().cacheBytes > 0}>
                <span>cache {formatBytes(props.size().cacheBytes)}</span>
              </Show>
            </p>
          </Show>
        </Loading>
      </Errored>
    </>
  );
}

const ICON = {
  viewBox: "0 0 16 16",
  width: "14",
  height: "14",
  "aria-hidden": "true",
} as const;

/** An issue: the open ring, with a dot. */
function IssueIcon() {
  return (
    <svg {...ICON}>
      <circle cx="8" cy="8" r="5.75" />
      <circle cx="8" cy="8" r="1.25" class="is-filled" />
    </svg>
  );
}

/** A proposal: a branch that goes back into another. */
function ProposalIcon() {
  return (
    <svg {...ICON}>
      <circle cx="4.5" cy="3.5" r="1.5" />
      <circle cx="4.5" cy="12.5" r="1.5" />
      <circle cx="11.5" cy="12.5" r="1.5" />
      <path d="M4.5 5v6M11.5 11V6.5a2 2 0 0 0-2-2H7M8.5 3 7 4.5 8.5 6" />
    </svg>
  );
}
