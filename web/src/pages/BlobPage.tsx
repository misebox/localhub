import { useLocation, useParams } from "@solidjs/router";
import { createEffect, createMemo, For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { FileContent } from "../api/types.ts";
import { PathLinks } from "../components/PathLinks.tsx";
import { RefHeader } from "../components/RefHeader.tsx";
import { formatCount, formatSize } from "../format.ts";
import { Skeleton } from "../ui";

export function BlobPage() {
  const params = useParams<{ at: string }>();
  const location = useLocation();
  const file = createRemote<FileContent>(
    () => `/api/blob?${new URLSearchParams({ at: params.at ?? "" })}`,
  );
  const target = createMemo(() => Number(/^#L(\d+)$/.exec(location.hash)?.[1] ?? 0));

  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <RefHeader branch={file().ref} tab="Files" />
      <PathLinks branch={file().ref} path={file().path} />
      <p class="muted">
        {file().isBinary ? "" : `${formatCount(file().lines.length, "line")}, `}
        {formatSize(file().size)}
      </p>
      <Show when={!file().isBinary} fallback={<p>A binary file</p>}>
        <Lines lines={file().lines} target={target()} />
      </Show>
    </Loading>
  );
}

function Lines(props: { lines: readonly string[]; target: number }) {
  createEffect(
    () => props.target,
    (line) => {
      document.getElementById(`L${line}`)?.scrollIntoView({ block: "center" });
    },
  );
  return (
    <table class="code-table blob">
      <tbody>
        <For each={props.lines}>
          {(html, i) => (
            <tr id={`L${i() + 1}`} class={{ "is-target": props.target === i() + 1 }}>
              <td class="line-number">
                <a href={`#L${i() + 1}`} noscroll>
                  {i() + 1}
                </a>
              </td>
              <td class="line-code" innerHTML={html} />
            </tr>
          )}
        </For>
      </tbody>
    </table>
  );
}
