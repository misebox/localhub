import { useLocation, useParams } from "@solidjs/router";
import { createEffect, createMemo, createSignal, For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { FileContent } from "../api/types.ts";
import { CopyButton } from "../components/CopyButton.tsx";
import { MARKDOWN_VIEWS } from "../components/markdownViews.ts";
import { PathLinks } from "../components/PathLinks.tsx";
import { RefHeader } from "../components/RefHeader.tsx";
import { formatCount, formatSize } from "../format.ts";
import { SegmentedControl, Skeleton } from "../ui";

export function BlobPage() {
  const params = useParams<{ at: string }>();
  const location = useLocation();
  const file = createRemote<FileContent>(
    () => `/api/blob?${new URLSearchParams({ at: params.at ?? "" })}`,
  );
  const target = createMemo(() => Number(/^#L(\d+)$/.exec(location.hash)?.[1] ?? 0));
  // A Markdown file is formatted unless a line of it is linked to.
  const [view, setView] = createSignal(() => (target() > 0 ? "source" : "formatted"));
  const formatted = () => (view() === "formatted" ? file().html : null);

  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <RefHeader branch={file().ref} tab="Files" />
      <PathLinks branch={file().ref} path={file().path} />
      <div class="row-actions">
        <span class="muted">
          {file().isBinary ? "" : `${formatCount(file().lines.length, "line")}, `}
          {formatSize(file().size)}
        </span>
        <Show when={file().html !== null}>
          <SegmentedControl
            size="sm"
            label="View"
            value={view()}
            options={MARKDOWN_VIEWS}
            onChange={setView}
          />
        </Show>
        <Show when={!file().isBinary}>
          <CopyButton
            class="push-end"
            text={() => file().lines.map(textOf).join("\n")}
            label={`the contents of ${file().path}`}
          />
        </Show>
      </div>
      <Show when={!file().isBinary} fallback={<p>A binary file</p>}>
        <Show when={formatted()} fallback={<Lines lines={file().lines} target={target()} />}>
          {(html) => <div class="prose markdown-file" innerHTML={html()} />}
        </Show>
      </Show>
    </Loading>
  );
}

/** The text of a highlighted line. */
function textOf(html: string): string {
  const template = document.createElement("template");
  template.innerHTML = html;
  return template.content.textContent;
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
