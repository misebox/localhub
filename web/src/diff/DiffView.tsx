import type { JSX } from "@solidjs/web";
import { For, Show } from "solid-js";
import type { DiffLine, FileDiff } from "../api/types.ts";
import { formatCount } from "../format.ts";
import { blobHref } from "../paths.ts";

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
}

export function DiffView(props: DiffViewProps) {
  const sum = (key: "addedCount" | "removedCount") =>
    props.files.reduce((total, file) => total + file[key], 0);
  return (
    <div class="diff">
      <div class="diff-summary">
        <p>
          {formatCount(props.files.length, "file")} changed{" "}
          <ChangeCounts added={sum("addedCount")} removed={sum("removedCount")} />
        </p>
        <Show when={props.files.length > 1}>
          <ul>
            <For each={props.files}>
              {(file) => (
                <li>
                  <a href={`#${fileId(file)}`}>{file.path}</a>{" "}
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
          />
        )}
      </For>
    </div>
  );
}

type FileViewProps = Omit<DiffViewProps, "files"> & { file: FileDiff };

function FileView(props: FileViewProps) {
  return (
    <details class="diff-file" id={fileId(props.file)} open>
      <summary>
        <span class="diff-path">
          <Show when={props.file.oldPath}>{(oldPath) => <>{oldPath()} → </>}</Show>
          {props.file.path}
        </span>
        <Show when={props.file.change !== "modified"}>
          <span class="tag">{props.file.change}</span>
        </Show>
        <ChangeCounts added={props.file.addedCount} removed={props.file.removedCount} />
        <Show when={props.file.change !== "deleted" && props.commit}>
          {(commit) => (
            <a class="push-end" href={blobHref(commit(), props.file.path)}>
              View file
            </a>
          )}
        </Show>
      </summary>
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
  return `file-${encodeURIComponent(file.path)}`;
}
