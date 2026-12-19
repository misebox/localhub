import { useLocation } from "@solidjs/router";
import { For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Repository, Tree } from "../api/types.ts";
import { FileView } from "../components/FileView.tsx";
import { ProjectHeader } from "../components/ProjectHeader.tsx";
import { to } from "../project.ts";
import { Skeleton } from "../ui";

/** The files at the top that tell about the project, with or without an extension. */
const TOP_DOC =
  /^(readme|license|licence|contributing|changelog|code_of_conduct|security)(\.\w+)?$/i;
const MARKDOWN = /\.(md|markdown)$/i;

export function DocsPage() {
  const repository = createRemote<Repository>(() => "/api/repository");
  return (
    <>
      <ProjectHeader tab="Docs" />
      <Loading fallback={<Skeleton height="12rem" />}>
        <p class="muted">The documents on {repository().settings.baseBranch}.</p>
        <TopDocs branch={repository().settings.baseBranch} />
      </Loading>
    </>
  );
}

function TopDocs(props: { branch: string }) {
  const top = createRemote<Tree>(() => `/api/tree?${new URLSearchParams({ at: props.branch })}`);
  const paths = () =>
    filesOf(top())
      .filter((name) => TOP_DOC.test(name) || MARKDOWN.test(name))
      .toSorted(byReadmeFirst);
  const hasDocsFolder = () =>
    top().entries.some((entry) => entry.kind === "directory" && entry.name === "docs");
  return (
    <Show when={hasDocsFolder()} fallback={<DocList branch={props.branch} paths={paths()} />}>
      <FolderDocs branch={props.branch} before={paths()} />
    </Show>
  );
}

/** The Markdown files in docs/, after those at the top. */
function FolderDocs(props: { branch: string; before: string[] }) {
  const docs = createRemote<Tree>(
    () => `/api/tree?${new URLSearchParams({ at: `${props.branch}/docs` })}`,
  );
  const paths = () => [
    ...props.before,
    ...filesOf(docs())
      .filter((name) => MARKDOWN.test(name))
      .map((name) => `docs/${name}`),
  ];
  return <DocList branch={props.branch} paths={paths()} />;
}

function DocList(props: { branch: string; paths: string[] }) {
  const location = useLocation();
  const shown = () => {
    const wanted = new URLSearchParams(location.search).get("file");
    return props.paths.find((path) => path === wanted) ?? props.paths[0] ?? null;
  };
  return (
    <Show when={shown()} fallback={<p>There are no documents yet.</p>}>
      {(path) => (
        <div class="docs">
          <nav class="doc-list" aria-label="Documents">
            <For each={props.paths}>
              {(each) => (
                <a
                  href={to(`/project/docs?${new URLSearchParams({ file: each })}`)}
                  aria-current={each === path() ? "page" : undefined}
                >
                  {each}
                </a>
              )}
            </For>
          </nav>
          <FileView branch={props.branch} path={path()} />
        </div>
      )}
    </Show>
  );
}

function filesOf(tree: Tree): string[] {
  return tree.entries.filter((entry) => entry.kind === "file").map((entry) => entry.name);
}

function isReadme(name: string): boolean {
  return /^readme\b/i.test(name);
}

function byReadmeFirst(a: string, b: string): number {
  return Number(isReadme(b)) - Number(isReadme(a)) || a.localeCompare(b);
}
