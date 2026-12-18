import type { JSX } from "@solidjs/web";
import { createEffect, Errored, Loading, Show } from "solid-js";
import { createRemote } from "./api/createRemote.ts";
import { createRevision, RevisionContext } from "./api/revision.ts";
import type { Repository } from "./api/types.ts";
import { PageError } from "./components/PageError.tsx";
import { Router } from "./router.ts";
import { setRepositoryName } from "./title.ts";
import { Alert } from "./ui";

export function App() {
  const { revision, isOffline } = createRevision();
  return (
    <RevisionContext value={revision}>
      <Router>
        {(props) => (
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
        )}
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
  const repository = createRemote<Repository>(() => "/api/repository");
  return (
    <header class="top">
      <div class="inner">
        <a class="brand" href="/">
          <span class="mark" />
          LocalHub
        </a>
        <Errored fallback={null}>
          <Loading>
            <RepositoryName name={repository().name} />
          </Loading>
        </Errored>
        <nav>
          <a href="/">Overview</a>
          <a href="/issues">Issues</a>
          <a href="/proposals">Proposals</a>
          <a href="/branches">Branches</a>
          <a href="/project">Project</a>
        </nav>
      </div>
    </header>
  );
}

/** The repository's name in the top bar and in the browser tab's title. */
function RepositoryName(props: { name: string }) {
  createEffect(() => props.name, setRepositoryName);
  return <span class="repo">{props.name}</span>;
}
