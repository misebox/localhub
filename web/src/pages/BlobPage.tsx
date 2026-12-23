import { useLocation, useParams } from "@solidjs/router";
import {
  createEffect,
  createMemo,
  createSignal,
  For,
  Loading,
  Match,
  Show,
  Switch,
} from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { FileContent } from "../api/types.ts";
import { CopyButton } from "../components/CopyButton.tsx";
import { MARKDOWN_VIEWS } from "../components/markdownViews.ts";
import { PathLinks } from "../components/PathLinks.tsx";
import { RefHeader } from "../components/RefHeader.tsx";
import { formatCount, formatSize } from "../format.ts";
import { SVG } from "../item/previewKind.ts";
import { apiPath } from "../project.ts";
import { SegmentedControl, Skeleton } from "../ui";

/** The two ways to show an SVG file: drawn, or its source. */
const IMAGE_VIEWS = [
  { value: "formatted", label: "Image" },
  { value: "source", label: "Source" },
];

export function BlobPage() {
  const params = useParams<{ at: string }>();
  const location = useLocation();
  const query = () => new URLSearchParams({ at: params.at ?? "" });
  const file = createRemote<FileContent>(() => `/api/blob?${query()}`);
  const target = createMemo(() => Number(/^#L(\d+)$/.exec(location.hash)?.[1] ?? 0));
  // A Markdown file is formatted, and an SVG drawn, unless a line of it is linked to.
  const [view, setView] = createSignal(() => (target() > 0 ? "source" : "formatted"));
  const formatted = () => (view() === "formatted" ? file().html : null);
  const isImage = () => file().mediaType.startsWith("image/");
  const views = () => {
    if (file().html !== null) return MARKDOWN_VIEWS;
    return isImage() && !file().isBinary ? IMAGE_VIEWS : null;
  };

  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <RefHeader branch={file().ref} tab="Files" />
      <PathLinks branch={file().ref} path={file().path} />
      <div class="row-actions">
        <span class="muted">
          {file().isBinary ? "" : `${formatCount(file().lines.length, "line")}, `}
          {formatSize(file().size)}
        </span>
        <Show when={views()}>
          {(options) => (
            <SegmentedControl
              size="sm"
              label="View"
              value={view()}
              options={options()}
              onChange={setView}
            />
          )}
        </Show>
        <Show when={!file().isBinary}>
          <CopyButton
            class="push-end"
            text={() => file().lines.map(textOf).join("\n")}
            label={`the contents of ${file().path}`}
          />
        </Show>
      </div>
      <Switch fallback={<Lines lines={file().lines} target={target()} />}>
        <Match when={isImage() && (file().isBinary || view() === "formatted")}>
          <p class="preview">
            <img
              class={{ svg: file().mediaType === SVG }}
              src={apiPath(`/api/raw?${query()}`)}
              alt={file().path}
            />
          </p>
        </Match>
        <Match when={file().isBinary}>
          <p>A binary file</p>
        </Match>
        <Match when={formatted()}>
          {(html) => <div class="prose markdown-file" innerHTML={html()} />}
        </Match>
      </Switch>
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
