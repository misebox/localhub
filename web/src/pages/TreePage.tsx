import { useParams } from "@solidjs/router";
import { For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Tree } from "../api/types.ts";
import { FileView } from "../components/FileView.tsx";
import { PathLinks } from "../components/PathLinks.tsx";
import { RefHeader } from "../components/RefHeader.tsx";
import { blobHref, treeHref } from "../paths.ts";
import { Skeleton } from "../ui";

/** README.md first, then README.markdown, README.txt and README, in any case. */
const README_NAMES = ["readme.md", "readme.markdown", "readme.txt", "readme"];

export function TreePage() {
  const params = useParams<{ at: string }>();
  const tree = createRemote<Tree>(
    () => `/api/tree?${new URLSearchParams({ at: params.at ?? "" })}`,
  );
  const pathOf = (name: string) => (tree().path === "" ? name : `${tree().path}/${name}`);
  const hrefOf = ({ name, kind }: Tree["entries"][number]) =>
    kind === "directory" ? treeHref(tree().ref, pathOf(name)) : blobHref(tree().ref, pathOf(name));
  const readme = () => {
    const files = tree().entries.filter((entry) => entry.kind === "file");
    for (const wanted of README_NAMES) {
      const found = files.find((entry) => entry.name.toLowerCase() === wanted);
      if (found) return pathOf(found.name);
    }
    return null;
  };
  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <RefHeader branch={tree().ref} tab="Files" />
      <PathLinks branch={tree().ref} path={tree().path} />
      <ul class="file-list">
        <For each={tree().entries}>
          {(entry) => (
            <li>
              <a href={hrefOf(entry)} class={{ "is-directory": entry.kind === "directory" }}>
                {entry.name}
                {entry.kind === "directory" ? "/" : ""}
              </a>
            </li>
          )}
        </For>
      </ul>
      <Show when={readme()}>{(path) => <FileView branch={tree().ref} path={path()} />}</Show>
    </Loading>
  );
}
