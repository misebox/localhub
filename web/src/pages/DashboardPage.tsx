import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { ProjectSummary, Registration } from "../api/types.ts";
import { Age } from "../components/Age.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { formatCount } from "../format.ts";
import { createTask } from "../item/createTask.ts";
import { projectPath } from "../project.ts";
import { Button, Checkbox, EmptyState, Skeleton } from "../ui";

/** A card for each registered project, the last active first. */
export function DashboardPage() {
  const list = createRemote<{ projects: ProjectSummary[] }>(() => "/api/projects");
  const [showsHidden, setShowsHidden] = createSignal(false);
  const shown = () => list().projects.filter((project) => showsHidden() || project.isVisible);
  const hiddenCount = () => list().projects.filter((project) => !project.isVisible).length;
  return (
    <>
      <div class="title-bar">
        <PageTitle text="Dashboard" />
        <Loading>
          <Show when={hiddenCount() > 0}>
            <Checkbox
              label={`Show hidden (${hiddenCount()})`}
              checked={showsHidden()}
              onChange={setShowsHidden}
            />
          </Show>
        </Loading>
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
              {(project) => <ProjectCard project={project()} />}
            </For>
          </ul>
        </Show>
      </Loading>
    </>
  );
}

function ProjectCard(props: { project: ProjectSummary }) {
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
