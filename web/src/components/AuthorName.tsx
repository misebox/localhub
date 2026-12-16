import { Show } from "solid-js";
import type { Author } from "../api/types.ts";

export function AuthorName(props: { author: Author }) {
  return (
    <span class="author">
      <b>{props.author.name}</b>
      <Show when={props.author.kind === "agent"}>
        {" "}
        <span class="tag">agent</span>
      </Show>
    </span>
  );
}
