import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { ProjectSummary, Registration, UpdateResult, UpdateStatus } from "../api/types.ts";
import { Age } from "../components/Age.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { formatCount } from "../format.ts";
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
              {(project) => (
                <ProjectCard
                  project={project()}
                  isOutdated={status().outdated.includes(project().name)}
                />
              )}
            </For>
          </ul>
        </Show>
      </Loading>
    </>
  );
}

/**
 * The version of lh serve, and the Update localhub button: `lh update` in the
 * projects with older files, then lh serve again with the installed lh.
 */
function UpdateControl(props: { status: UpdateStatus }) {
  const task = createTask();
  const [failures, setFailures] = createSignal<UpdateResult["failures"]>([]);
  const [isRestarting, setIsRestarting] = createSignal(false);
  const installed = () => props.status.installedVersion;
  const isNewInstalled = () => installed() !== null && installed() !== props.status.version;
  const isNeeded = () => isNewInstalled() || props.status.outdated.length > 0;
  const reason = () => {
    if (installed() === null) return `Cannot run the installed lh at ${props.status.path}`;
    return isNeeded() ? undefined : "Everything is up to date";
  };
  const update = () =>
    void task.run(async () => {
      const result = await sendJson<UpdateResult>("POST", "/api/update");
      setFailures(result.failures);
      if (!result.restarts) return;
      setIsRestarting(true);
      await waitForRestart();
      location.reload();
    });
  return (
    <div class="update-control">
      <span class="muted">
        lh {props.status.version}
        <Show when={isNewInstalled()}>; lh {installed()} is installed</Show>
      </span>
      <Button
        size="sm"
        loading={task.isBusy()}
        disabled={!isNeeded() || installed() === null}
        title={reason()}
        onClick={update}
      >
        Update localhub
      </Button>
      <Show when={isRestarting()}>
        <span class="muted" role="status">
          Restarting lh serve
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

function ProjectCard(props: { project: ProjectSummary; isOutdated: boolean }) {
  const task = createTask();
  const setVisible = (isVisible: boolean) =>
    void task.run(() =>
      sendJson<Registration>("PATCH", `/api/projects/${props.project.urlName}/registration`, {
        isVisible,
      }),
    );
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
          <p>
            {formatCount(props.project.openIssues, "open issue")},{" "}
            {formatCount(props.project.openProposals, "open proposal")}
            <Show when={props.project.lastActivityAt}>
              {(at) => (
                <>
                  {" · "}
                  <Age at={at()} />
                </>
              )}
            </Show>
          </p>
        }
      >
        {(problem) => <p class="problem">{problem()}</p>}
      </Show>
      <p class="muted path">{props.project.path}</p>
      <Show when={props.project.version !== null}>
        <p class="muted">
          Files: {props.project.version ? `lh ${props.project.version}` : "unknown lh version"}
          <Show when={props.isOutdated}>
            {" "}
            <span class="tag">needs update</span>
          </Show>
        </p>
      </Show>
      <Button
        size="sm"
        variant="ghost"
        disabled={task.isBusy()}
        onClick={() => setVisible(!props.project.isVisible)}
      >
        {props.project.isVisible ? "Hide" : "Unhide"}
      </Button>
      <ErrorText message={task.error()} />
    </li>
  );
}
