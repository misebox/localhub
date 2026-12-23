import { useParams } from "@solidjs/router";
import { For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { CommitDetail } from "../api/types.ts";
import { CommitLink } from "../components/CommitLink.tsx";
import { CopyButton } from "../components/CopyButton.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { Time } from "../components/Time.tsx";
import { createLoadedFiles } from "../diff/createLoadedFiles.ts";
import { DiffView } from "../diff/DiffView.tsx";
import { treeHref } from "../paths.ts";
import { Skeleton } from "../ui";

export function CommitPage() {
  const params = useParams<{ hash: string }>();
  const path = () => `/api/commits/${encodeURIComponent(params.hash ?? "")}`;
  const commit = createRemote<CommitDetail>(path);
  const loaded = createLoadedFiles(path, () => commit().files);
  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <header class="item-header">
        <PageTitle text={commit().subject} />
        <div class="item-meta">
          <b>{commit().author}</b>
          <Time at={commit().committedAt} />
          <code>{commit().hash}</code>
          <Show when={commit().parents.length > 0}>
            <span>
              {commit().parents.length > 1 ? "Parents" : "Parent"}{" "}
              <For each={commit().parents}>
                {(parent) => (
                  <>
                    <CommitLink hash={parent} />{" "}
                  </>
                )}
              </For>
            </span>
          </Show>
          <a class="push-end" href={treeHref(commit().hash)}>
            Browse files
          </a>
          <CopyButton
            text={() => [commit().subject, commit().body].filter(Boolean).join("\n\n")}
            label="the commit message"
          />
        </div>
      </header>
      <Show when={commit().body !== ""}>
        <p class="commit-body">{commit().body}</p>
      </Show>
      <DiffView files={loaded.files()} commit={commit().hash} onLoad={loaded.load} />
    </Loading>
  );
}
