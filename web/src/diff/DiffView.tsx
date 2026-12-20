import type { JSX } from "@solidjs/web";
import { createEffect, createSignal, flush, For, Show } from "solid-js";
import type { DiffLine, FileDiff } from "../api/types.ts";
import { formatCount } from "../format.ts";
import { blobHref } from "../paths.ts";
import { Button } from "../ui";
import type { ViewedFiles } from "./createViewedFiles.ts";

/** Opens or folds one file, or all files when path is null. */
interface Fold {
  open: boolean;
  path: string | null;
}

export interface LinePlace {
  path: string;
  line: number;
}

interface DiffViewProps {
  files: readonly FileDiff[];
  /** The commit after the changes; links open its files. */
  commit?: string | undefined;
  /** Makes the new line numbers buttons. */
  onPickLine?: ((place: LinePlace) => void) | undefined;
  /** Table rows under a line of the new file. */
  below?: ((place: LinePlace) => JSX.Element) | undefined;
  /** What stands between a file's name and its changes. */
  top?: ((path: string) => JSX.Element) | undefined;
  /** Adds a button that marks a file as viewed and folds it. */
  viewed?: ViewedFiles | undefined;
}

export function DiffView(props: DiffViewProps) {
  const sum = (key: "addedCount" | "removedCount") =>
    props.files.reduce((total, file) => total + file[key], 0);
  const viewedCount = () => props.files.filter((file) => props.viewed?.has(file)).length;
  const [fold, setFold] = createSignal<Fold | null>(null);

  // The router moves to the hash only when it changes, and the file may be folded.
  function showFile(file: FileDiff): void {
    setFold({ open: true, path: file.path });
    flush();
    document.getElementById(fileId(file))?.scrollIntoView();
  }

  return (
    <div class="diff">
      <div class="diff-summary">
        <p class="diff-head">
          <span>
            {formatCount(props.files.length, "file")} changed{" "}
            <ChangeCounts added={sum("addedCount")} removed={sum("removedCount")} />
            <Show when={viewedCount() > 0}>
              <span class="muted">, {viewedCount()} viewed</span>
            </Show>
          </span>
          <Show when={props.files.length > 1}>
            <span class="actions">
              <Button
                size="sm"
                variant="ghost"
                onClick={() => setFold({ open: false, path: null })}
              >
                Collapse all
              </Button>
              <Button size="sm" variant="ghost" onClick={() => setFold({ open: true, path: null })}>
                Expand all
              </Button>
            </span>
          </Show>
        </p>
        <Show when={props.files.length > 1}>
          <ul>
            <For each={props.files}>
              {(file) => (
                <li>
                  <a href={`#${encodeURIComponent(fileId(file))}`} onClick={() => showFile(file)}>
                    {file.path}
                  </a>{" "}
                  <ChangeCounts added={file.addedCount} removed={file.removedCount} />
                </li>
              )}
            </For>
          </ul>
        </Show>
      </div>
      <For each={props.files}>
        {(file) => (
          <FileView
            file={file}
            commit={props.commit}
            onPickLine={props.onPickLine}
            below={props.below}
            top={props.top}
            viewed={props.viewed}
            fold={fold()}
          />
        )}
      </For>
    </div>
  );
}

type FileViewProps = Omit<DiffViewProps, "files"> & { file: FileDiff; fold: Fold | null };

function FileView(props: FileViewProps) {
  const isViewed = () => props.viewed?.has(props.file) ?? false;
  const [isOpen, setIsOpen] = createSignal(() => !isViewed());
  createEffect(
    () => props.fold,
    (fold) => {
      if (fold && (fold.path === null || fold.path === props.file.path)) setIsOpen(fold.open);
    },
    { defer: true },
  );

  function followToggle(details: HTMLDetailsElement): void {
    setIsOpen(details.open);
    // Its name may have been stuck to the top of the window, far below its place.
    if (!details.open && details.getBoundingClientRect().top < 0) {
      details.scrollIntoView({ block: "nearest" });
    }
  }

  return (
    <details
      class="diff-file"
      id={fileId(props.file)}
      open={isOpen()}
      onToggle={(event) => followToggle(event.currentTarget)}
    >
      <summary>
        <span class="diff-path">
          <Show when={props.file.oldPath}>{(oldPath) => <>{oldPath()} → </>}</Show>
          {props.file.path}
        </span>
        <Show when={props.file.change !== "modified"}>
          <span class="tag">{props.file.change}</span>
        </Show>
        <ChangeCounts added={props.file.addedCount} removed={props.file.removedCount} />
        <span class="actions">
          <Show when={props.file.change !== "deleted" && props.commit}>
            {(commit) => <a href={blobHref(commit(), props.file.path)}>View file</a>}
          </Show>
          <Show when={props.viewed}>
            {(viewed) => (
              <button
                type="button"
                class="viewed-button"
                aria-pressed={isViewed() ? "true" : "false"}
                onClick={() => viewed().set(props.file, !isViewed())}
              >
                Viewed
              </button>
            )}
          </Show>
        </span>
      </summary>
      {props.top?.(props.file.path)}
      <Show when={props.file.isBinary}>
        <p class="muted">A binary file</p>
      </Show>
      <Show when={props.file.hunks.length > 0}>
        <table class="code-table">
          <For each={props.file.hunks}>
            {(hunk) => (
              <tbody>
                <For each={hunk.lines}>
                  {(line) => (
                    <LineRow
                      line={line}
                      path={props.file.path}
                      onPickLine={props.onPickLine}
                      below={props.below}
                    />
                  )}
                </For>
              </tbody>
            )}
          </For>
        </table>
      </Show>
    </details>
  );
}

type LineRowProps = Pick<DiffViewProps, "onPickLine" | "below"> & { line: DiffLine; path: string };

function LineRow(props: LineRowProps) {
  const place = (): LinePlace | null =>
    props.line.newNumber === null ? null : { path: props.path, line: props.line.newNumber };
  const below = () => {
    const shown = place();
    return shown && props.below?.(shown);
  };
  return (
    <>
      <tr class={`diff-${props.line.kind}`}>
        <td class="line-number">{props.line.oldNumber}</td>
        <td class="line-number">
          <Show when={props.onPickLine && place()} fallback={props.line.newNumber}>
            {(picked) => (
              <button
                type="button"
                aria-label={`Comment on line ${picked().line}`}
                onClick={() => props.onPickLine?.(picked())}
              >
                {picked().line}
              </button>
            )}
          </Show>
        </td>
        <td class="line-code" innerHTML={props.line.html} />
      </tr>
      {below()}
    </>
  );
}

function ChangeCounts(props: { added: number; removed: number }) {
  return (
    <Show when={props.added + props.removed > 0}>
      <span class="change-counts">
        <span class="added">+{props.added}</span> <span class="removed">−{props.removed}</span>
      </span>
    </Show>
  );
}

function fileId(file: FileDiff): string {
  return `file-${file.path}`;
}
