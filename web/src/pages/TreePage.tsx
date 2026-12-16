import { useParams } from "@solidjs/router";
import { For, Loading } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Tree } from "../api/types.ts";
import { PathLinks } from "../components/PathLinks.tsx";
import { RefHeader } from "../components/RefHeader.tsx";
import { blobHref, treeHref } from "../paths.ts";
import { Skeleton } from "../ui";

export function TreePage() {
  const params = useParams<{ at: string }>();
  const tree = createRemote<Tree>(
    () => `/api/tree?${new URLSearchParams({ at: params.at ?? "" })}`,
  );
  const hrefOf = ({ name, kind }: Tree["entries"][number]) => {
    const path = tree().path === "" ? name : `${tree().path}/${name}`;
    return kind === "directory" ? treeHref(tree().ref, path) : blobHref(tree().ref, path);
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
    </Loading>
  );
}
