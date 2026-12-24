import type { JSX } from "@solidjs/web";
import { createEffect, createMemo, createSignal, flush, For, onSettled, Show } from "solid-js";
import { getJson } from "../api/client.ts";
import type { DiffFold, DiffLine, FileContent, FileDiff } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { formatCount } from "../format.ts";
import { createTask } from "../item/createTask.ts";
import { blobHref } from "../paths.ts";
import { Button } from "../ui";
import type { ViewedFiles } from "./createViewedFiles.ts";
import {
  expand,
  expandersOf,
  findGaps,
  NONE_SHOWN,
  shownLines,
  type Expander,
  type Gap,
  type Shown,
} from "./gaps.ts";
import { whenNear } from "./whenNear.ts";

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
  /** The commit after the changes; links open its files, and the lines around a change come from it. */
  commit?: string | undefined;
  /** Makes the new line numbers buttons. */
  onPickLine?: ((place: LinePlace) => void) | undefined;
  /** Table rows under a line of the new file. */
  below?: ((place: LinePlace) => JSX.Element) | undefined;
  /** What stands between a file's name and its changes. */
  top?: ((path: string) => JSX.Element) | undefined;
  /** Adds a button that marks a file as viewed and folds it. */
  viewed?: ViewedFiles | undefined;
  /** Adds a button that loads the whole diff of a folded file. */
  onLoad?: ((path: string) => Promise<void>) | undefined;
  /** Whether a file shows its lines before it comes near the window. */
  isEager?: ((path: string) => boolean) | undefined;
}

const FOLD_REASONS: Record<DiffFold, string> = {
  generated: "Generated file not shown.",
  large: "Large diff not shown.",
  total: "Not loaded: the diff is too large to show all files.",
  huge: "Too large to show here.",
};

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
            onLoad={props.onLoad}
            isEager={props.isEager}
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
  const [isNear, setIsNear] = createSignal(false);
  const lineCount = () => props.file.hunks.reduce((count, hunk) => count + hunk.lines.length, 0);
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
      <Show when={props.file.folded}>
        {(folded) => <FoldedNote folded={folded()} path={props.file.path} onLoad={props.onLoad} />}
      </Show>
      <Show when={props.file.hunks.length > 0}>
        <Show
          when={isNear() || props.isEager?.(props.file.path)}
          fallback={<Placeholder lines={lineCount()} onNear={() => setIsNear(true)} />}
        >
          <Hunks
            file={props.file}
            commit={props.commit}
            onPickLine={props.onPickLine}
            below={props.below}
          />
        </Show>
      </Show>
    </details>
  );
}

type HunksProps = Pick<DiffViewProps, "commit" | "onPickLine" | "below"> & { file: FileDiff };

/** The hunks of a file, and the unchanged lines between them that a click shows. */
function Hunks(props: HunksProps) {
  const [lines, setLines] = createSignal<readonly string[] | null>(null);
  const [shown, setShown] = createSignal<ReadonlyMap<number, Shown>>(new Map());
  const loading = createTask();
  // A deleted file has no lines around its change.
  const source = () => (props.file.change === "deleted" ? undefined : props.commit);
  const gaps = createMemo(() =>
    source() ? findGaps(props.file.hunks, lines()?.length ?? null) : [],
  );

  function show(index: number, expander: Expander): void {
    const commit = source();
    if (!commit) return;
    void loading.run(async () => {
      const read = lines() ?? (await readLines(commit, props.file.path));
      setLines(read);
      const gap = findGaps(props.file.hunks, read.length)[index];
      if (!gap) return;
      const next = expand(gap, shown().get(index) ?? NONE_SHOWN, expander);
      setShown(new Map([...shown(), [index, next]]));
    });
  }

  function GapAt(own: { index: number }) {
    const shownAt = () => shown().get(own.index) ?? NONE_SHOWN;
    return (
      <Show when={gaps()[own.index]}>
        {(gap) => (
          <GapRows
            gap={gap()}
            expanders={expandersOf(own.index, gaps().length, gap(), shownAt())}
            shown={shownAt()}
            lines={lines()}
            path={props.file.path}
            isBusy={loading.isBusy()}
            onExpand={(expander) => show(own.index, expander)}
          />
        )}
      </Show>
    );
  }

  return (
    <>
      <table class="code-table">
        <For each={props.file.hunks}>
          {(hunk, index) => (
            <>
              <GapAt index={index()} />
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
            </>
          )}
        </For>
        <GapAt index={props.file.hunks.length} />
      </table>
      <ErrorText message={loading.error()} />
    </>
  );
}

const EXPANDER_LABELS: Record<Expander, string> = {
  down: "Expand down",
  up: "Expand up",
  all: "Expand all",
};

interface GapRowsProps {
  gap: Gap;
  expanders: readonly Expander[];
  shown: Shown;
  lines: readonly string[] | null;
  path: string;
  isBusy: boolean;
  onExpand: (expander: Expander) => void;
}

/** The shown lines of a gap, with a row of buttons between them while some are hidden. */
function GapRows(props: GapRowsProps) {
  const shownRows = createMemo(() =>
    props.lines ? shownLines(props.gap, props.shown, props.lines) : { top: [], bottom: [] },
  );
  const isEmpty = () => props.expanders.length === 0 && props.shown.top + props.shown.bottom === 0;
  return (
    <Show when={!isEmpty()}>
      <tbody class="diff-gap">
        <For each={shownRows().top}>{(line) => <LineRow line={line} path={props.path} />}</For>
        <Show when={props.expanders.length > 0}>
          <tr class="diff-expander">
            <td colspan="2" class="expander-buttons">
              <For each={props.expanders}>
                {(expander) => (
                  <button
                    type="button"
                    class={`expand-${expander}`}
                    aria-label={EXPANDER_LABELS[expander]}
                    title={EXPANDER_LABELS[expander]}
                    disabled={props.isBusy}
                    onClick={() => props.onExpand(expander)}
                  />
                )}
              </For>
            </td>
            <td class="line-code">{props.gap.header}</td>
          </tr>
        </Show>
        <For each={shownRows().bottom}>{(line) => <LineRow line={line} path={props.path} />}</For>
      </tbody>
    </Show>
  );
}

async function readLines(commit: string, path: string): Promise<readonly string[]> {
  const search = new URLSearchParams({ at: `${commit}/${path}` });
  return (await getJson<FileContent>(`/api/blob?${search}`)).lines;
}

/** Stands for the lines of a file until it comes near the window, about as tall as they are. */
function Placeholder(props: { lines: number; onNear: () => void }) {
  let element: HTMLDivElement | undefined;
  onSettled(() => element && whenNear(element, props.onNear));
  return (
    <div ref={(el) => (element = el)} class="diff-placeholder" style={{ "--lines": props.lines }} />
  );
}

type FoldedNoteProps = Pick<DiffViewProps, "onLoad"> & { folded: DiffFold; path: string };

function FoldedNote(props: FoldedNoteProps) {
  const loading = createTask();
  return (
    <div class="diff-folded">
      <span class="muted">{FOLD_REASONS[props.folded]}</span>
      <Show when={props.folded !== "huge" && props.onLoad}>
        {(load) => (
          <Button
            size="sm"
            loading={loading.isBusy()}
            onClick={() => void loading.run(() => load()(props.path))}
          >
            Load diff
          </Button>
        )}
      </Show>
      <ErrorText message={loading.error()} />
    </div>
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
