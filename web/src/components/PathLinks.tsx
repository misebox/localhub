import { For, Show } from "solid-js";
import { treeHref } from "../paths.ts";

/** The directories of a path as links, then its own name. */
export function PathLinks(props: { branch: string; path: string }) {
  const parents = () => {
    const parts = props.path.split("/").slice(0, -1);
    return parts.map((name, i) => ({ name, path: parts.slice(0, i + 1).join("/") }));
  };
  return (
    <p class="path-links">
      <Show when={props.path !== ""} fallback="/">
        <a href={treeHref(props.branch)} aria-label="All files">
          /
        </a>
        <For each={parents()}>
          {(parent) => (
            <>
              {" "}
              <a href={treeHref(props.branch, parent.path)}>{parent.name}</a> /
            </>
          )}
        </For>{" "}
        <b>{props.path.split("/").at(-1)}</b>
      </Show>
    </p>
  );
}
