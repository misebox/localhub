import { useLocation, useNavigate } from "@solidjs/router";
import type { JSX } from "@solidjs/web";
import { createEffect, Errored, For, Loading, Show } from "solid-js";
import { createRemote } from "./api/createRemote.ts";
import { createRevision, RevisionContext } from "./api/revision.ts";
import type { GlobalSettings, ProjectSummary, Repository } from "./api/types.ts";
import { PageError } from "./components/PageError.tsx";
import { currentProject, followLocation, projectPath, to } from "./project.ts";
import { Router } from "./router.ts";
import { setTimeZone } from "./timeZone.ts";
import { setRepositoryName } from "./title.ts";
import { Alert } from "./ui";

export function App() {
  const { revision, isOffline } = createRevision();
  return (
    <RevisionContext value={revision}>
      <Router>
        {(props) => {
          followLocation(useLocation());
          return (
            <>
              <TopBar />
              <main>
                <Show when={isOffline()}>
                  <Alert variant="warning">
                    lh serve is not running. The page updates when it is back.
                  </Alert>
                </Show>
                <Page>{props.children}</Page>
              </main>
            </>
          );
        }}
      </Router>
    </RevisionContext>
  );
}

function Page(props: { children: JSX.Element }) {
  return (
    <Errored fallback={(error, reset) => <PageError error={error()} onRetry={reset} />}>
      {props.children}
    </Errored>
  );
}

function TopBar() {
  return (
    <header class="top">
      <div class="inner">
        <a class="brand" href="/">
          <span class="mark" />
          LocalHub
        </a>
        <Errored fallback={null}>
          <Loading>
            <ProjectMenu />
            <TimeZoneSetting />
          </Loading>
        </Errored>
        <a class="gear" href="/settings" aria-label="Global Settings" title="Global Settings">
          ⚙
        </a>
        <Show when={currentProject()} fallback={<RepositoryName name="" />}>
          <Errored fallback={null}>
            <Loading>
              <ProjectRepositoryName />
            </Loading>
          </Errored>
          <nav>
            <a href={to("/")}>Overview</a>
            <a href={to("/issues")}>Issues</a>
            <a href={to("/proposals")}>Proposals</a>
            <a href={to("/branches")}>Branches</a>
            <a href={to("/project")}>Project</a>
          </nav>
        </Show>
      </div>
    </header>
  );
}

/** Goes to another project's overview. Hidden projects are left out, but for the current one. */
/** Shows the times on every page in the global time zone. */
function TimeZoneSetting() {
  const settings = createRemote<GlobalSettings>(() => "/api/global-settings");
  createEffect(() => settings().timeZone, setTimeZone);
  return null;
}

function ProjectMenu() {
  const list = createRemote<{ projects: ProjectSummary[] }>(() => "/api/projects");
  const navigate = useNavigate();
  const shown = () =>
    list()
      .projects.filter((project) => project.isVisible || project.urlName === currentProject())
      .toSorted((a, b) => a.name.localeCompare(b.name));
  return (
    <select
      class="project-menu"
      aria-label="Project"
      value={currentProject()}
      onChange={(event) => {
        const next = event.currentTarget.value;
        navigate(next === "" ? "/" : projectPath(next));
      }}
    >
      <option value="">All projects</option>
      <For each={shown()} keyed={(project) => project.urlName}>
        {(project) => <option value={project().urlName}>{project().name}</option>}
      </For>
    </select>
  );
}

function ProjectRepositoryName() {
  const repository = createRemote<Repository>(() => "/api/repository");
  return <RepositoryName name={repository().name} />;
}

/** The repository's name in the top bar and in the browser tab's title. */
function RepositoryName(props: { name: string }) {
  createEffect(() => props.name, setRepositoryName);
  return (
    <Show when={props.name}>
      <span class="repo">{props.name}</span>
    </Show>
  );
}
