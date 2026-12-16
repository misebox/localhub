import { Show } from "solid-js";
import type { Commit } from "../api/types.ts";
import { CommitLink } from "../components/CommitLink.tsx";
import { Time } from "../components/Time.tsx";

export function CommitLine(props: { commit: Commit }) {
  return (
    <p class={["commit", { "is-replaced": props.commit.isReplaced }]}>
      <CommitLink hash={props.commit.hash} /> <b>{props.commit.subject}</b>{" "}
      <Show when={props.commit.isReplaced}>
        <span class="tag">replaced</span>{" "}
      </Show>
      <Time at={props.commit.committedAt} />
    </p>
  );
}
