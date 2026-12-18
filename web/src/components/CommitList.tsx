import { For, Show } from "solid-js";
import type { Commit } from "../api/types.ts";
import { commitHref } from "../paths.ts";
import { CommitLink } from "./CommitLink.tsx";
import { Time } from "./Time.tsx";

export function CommitList(props: { commits: readonly Commit[] }) {
  return (
    <ul class="commit-list">
      <For each={props.commits}>
        {(commit) => (
          <li class={{ "is-replaced": commit.isReplaced }}>
            <a class="commit-subject" href={commitHref(commit.hash)}>
              {commit.subject}
            </a>
            <Show when={commit.isReplaced}>
              <span class="tag">replaced</span>
            </Show>
            <span class="push-end">
              <CommitLink hash={commit.hash} /> <Time at={commit.committedAt} />
            </span>
          </li>
        )}
      </For>
    </ul>
  );
}
