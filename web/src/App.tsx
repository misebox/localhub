import type { JSX } from "@solidjs/web";
import { Errored, Loading, Show } from "solid-js";
import { createRemote } from "./api/createRemote.ts";
import { createRevision, RevisionContext } from "./api/revision.ts";
import type { Repository } from "./api/types.ts";
import { PageError } from "./components/PageError.tsx";
import { Router } from "./router.ts";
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
            <span class="repo">{repository().name}</span>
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
