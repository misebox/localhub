import { useLocation } from "@solidjs/router";
import type { JSX } from "@solidjs/web";
import { createEffect, Errored, For, Loading, Show } from "solid-js";
import { createRemote } from "./api/createRemote.ts";
import { createRevision, RevisionContext } from "./api/revision.ts";
import type { GlobalSettings, ProjectSummary, Repository } from "./api/types.ts";
import { ImageViewer } from "./components/ImageViewer.tsx";
import { PageError } from "./components/PageError.tsx";
import { currentProject, followLocation, projectPath, to } from "./project.ts";
import { Router } from "./router.ts";
import { sectionOf, type Section } from "./section.ts";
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
                <ImageViewer>
                  <Page>{props.children}</Page>
                </ImageViewer>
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
          <span class="brand-name">LocalHub</span>
        </a>
        <Errored fallback={null}>
          <Loading>
            <ProjectSwitcher />
            <TimeZoneSetting />
          </Loading>
        </Errored>
        <Show when={currentProject()} fallback={<RepositoryName name="" />}>
          <Errored fallback={null}>
            <Loading>
              <ProjectRepositoryName />
            </Loading>
          </Errored>
          <ProjectNav />
        </Show>
        <a class="gear" href="/settings" aria-label="Global Settings" title="Global Settings">
          <GearIcon />
        </a>
      </div>
    </header>
  );
}

const NAV: { section: Section; path: string }[] = [
  { section: "Overview", path: "/" },
  { section: "Issues", path: "/issues" },
  { section: "Proposals", path: "/proposals" },
  { section: "Branches", path: "/branches" },
  { section: "Docs", path: "/docs" },
  { section: "Scratch", path: "/scratch" },
  { section: "Activity", path: "/activity" },
  { section: "Settings", path: "/settings" },
];

/** The project menu: the parts of the open project. */
function ProjectNav() {
  const location = useLocation();
  const current = () =>
    sectionOf(location.pathname.slice(projectPath(currentProject(), "").length) || "/");
  return (
    <nav>
      <For each={NAV}>
        {(link) => (
          <a
            href={to(link.path)}
            class={{ "is-current": current() === link.section }}
            aria-current={current() === link.section ? "page" : undefined}
          >
            {link.section}
          </a>
        )}
      </For>
    </nav>
  );
}

function GearIcon() {
  return (
    <svg
      width="20"
      height="20"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z" />
      <circle cx="12" cy="12" r="3" />
    </svg>
  );
}

/** Shows the times on every page in the global time zone. */
function TimeZoneSetting() {
  const settings = createRemote<GlobalSettings>(() => "/api/global-settings");
  createEffect(() => settings().timeZone, setTimeZone);
  return null;
}

/**
 * The current project's name, which goes to its overview, and a menu of the other projects.
 * Hidden projects are left out of the menu, but for the current one.
 */
function ProjectSwitcher() {
  const list = createRemote<{ projects: ProjectSummary[] }>(() => "/api/projects");
  const location = useLocation();
  const current = () => list().projects.find((project) => project.urlName === currentProject());
  const shown = () =>
    list()
      .projects.filter((project) => project.isVisible || project.urlName === currentProject())
      .toSorted((a, b) => a.name.localeCompare(b.name));
  return (
    <div class="project-switcher">
      <Show when={current()}>
        {(project) => (
          <a class="project-name" href={projectPath(project().urlName)}>
            {project().name}
          </a>
        )}
      </Show>
      <button
        type="button"
        class="project-menu-button"
        popovertarget="project-menu"
        aria-label="Switch project"
        title="Switch project"
      >
        <svg
          width="16"
          height="16"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="m6 9 6 6 6-6" />
        </svg>
      </button>
      <ul
        id="project-menu"
        class="project-menu"
        popover
        onClick={(event) => {
          if (event.target instanceof HTMLAnchorElement) event.currentTarget.hidePopover();
        }}
      >
        <li>
          <a href="/" aria-current={location.pathname === "/" ? "page" : undefined}>
            All projects
          </a>
        </li>
        <For each={shown()} keyed={(project) => project.urlName}>
          {(project) => (
            <li>
              <a
                href={projectPath(project().urlName)}
                aria-current={project().urlName === currentProject() ? "page" : undefined}
              >
                {project().name}
              </a>
            </li>
          )}
        </For>
      </ul>
    </div>
  );
}

function ProjectRepositoryName() {
  const repository = createRemote<Repository>(() => "/api/repository");
  return <RepositoryName name={repository().name} />;
}

/** Puts the repository's name in the browser tab's title. */
function RepositoryName(props: { name: string }) {
  createEffect(() => props.name, setRepositoryName);
  return null;
}
