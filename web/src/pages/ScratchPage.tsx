import { useLocation, useNavigate } from "@solidjs/router";
import { createSignal, For, Loading, onCleanup, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { ScratchFile, ScratchHit, ScratchList } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { TextSettingEditor } from "../components/TextSettingView.tsx";
import { formatMinute, formatSize } from "../format.ts";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { createTask } from "../item/createTask.ts";
import { apiPath, to } from "../project.ts";
import { timeZone } from "../timeZone.ts";
import {
  Button,
  Dialog,
  DialogBody,
  DialogFooter,
  DialogHeader,
  EmptyState,
  SearchField,
  Skeleton,
  TextArea,
  TextField,
} from "../ui";

const ABOUT = "Files of this project that are not committed. lh keeps them in .localhub/scratch/.";

/** A page of this one: a folder, a file, or the hits of a search. */
function scratchHref(place: { folder?: string; file?: string; q?: string }): string {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(place)) if (value) params.set(key, value);
  const query = params.toString();
  return to(query === "" ? "/scratch" : `/scratch?${query}`);
}

function parentOf(path: string): string {
  return path.split("/").slice(0, -1).join("/");
}

function join(folder: string, name: string): string {
  return folder === "" ? name : `${folder}/${name}`;
}

const withPath = (path: string) => new URLSearchParams({ path }).toString();

export function ScratchPage() {
  const location = useLocation();
  const navigate = useNavigate();
  const params = () => new URLSearchParams(location.search);
  const file = () => params().get("file");
  const query = () => params().get("q") ?? "";
  const folder = () => {
    const shown = file();
    return shown === null ? (params().get("folder") ?? "") : parentOf(shown);
  };
  // lh serve does not watch the folders inside: read again after each change and on focus.
  const [reads, setReads] = createSignal(0);
  const reread = () => setReads((n) => n + 1);
  window.addEventListener("focus", reread);
  onCleanup(() => window.removeEventListener("focus", reread));
  const [search, setSearch] = createSignal(() => query());
  const [isAdding, setIsAdding] = createSignal<"file" | "folder" | null>(null);

  return (
    <>
      <PageTitle text="Scratch" />
      <p class="muted">{ABOUT}</p>
      <div class="listbar">
        <FolderLinks folder={folder()} />
        <div class="filters">
          <SearchField
            aria-label="Search scratch files"
            placeholder="Search names and text"
            value={search()}
            onInput={setSearch}
            onSearch={(text) => navigate(scratchHref({ q: text.trim() }))}
            onClear={() => navigate(scratchHref({ folder: folder() }))}
          />
          <Button onClick={() => setIsAdding("file")}>New file</Button>
          <Button onClick={() => setIsAdding("folder")}>New folder</Button>
        </div>
      </div>
      <NewFileDialog
        open={isAdding() === "file"}
        folder={folder()}
        onDone={(path) => {
          reread();
          navigate(scratchHref({ file: path }));
        }}
        onClose={() => setIsAdding(null)}
      />
      <PathDialog
        open={isAdding() === "folder"}
        title="New folder"
        label="Folder"
        initial={folder() === "" ? "" : `${folder()}/`}
        submitLabel="Make folder"
        onSave={async (path) => {
          await sendJson("POST", `/api/scratch/folder?${withPath(path)}`);
          reread();
          navigate(scratchHref({ folder: path }));
        }}
        onClose={() => setIsAdding(null)}
      />
      <Show
        when={query()}
        fallback={
          <div class="docs scratch">
            <Loading fallback={<Skeleton height="8rem" />}>
              <FolderList folder={folder()} file={file()} reads={reads()} />
            </Loading>
            <Show when={file()} fallback={<FolderPanel folder={folder()} onChange={reread} />}>
              {(path) => (
                <Loading fallback={<Skeleton height="12rem" />}>
                  <FileViewer path={path()} onChange={reread} reads={reads()} />
                </Loading>
              )}
            </Show>
          </div>
        }
      >
        {(text) => (
          <Loading fallback={<Skeleton height="8rem" />}>
            <SearchResults query={text()} reads={reads()} />
          </Loading>
        )}
      </Show>
    </>
  );
}

/** The folders of the open one as links, from the top. */
function FolderLinks(props: { folder: string }) {
  const parents = () => {
    const parts = props.folder === "" ? [] : props.folder.split("/");
    return parts.map((name, i) => ({ name, path: parts.slice(0, i + 1).join("/") }));
  };
  return (
    <p class="path-links">
      <a href={scratchHref({})} aria-label="Top folder">
        scratch
      </a>{" "}
      /
      <For each={parents()}>
        {(parent) => (
          <>
            {" "}
            <a href={scratchHref({ folder: parent.path })}>{parent.name}</a> /
          </>
        )}
      </For>
    </p>
  );
}

function FolderList(props: { folder: string; file: string | null; reads: number }) {
  const list = createRemote<ScratchList>(
    () => `/api/scratch?${withPath(props.folder)}&read=${props.reads}`,
  );
  return (
    <Show
      when={list().entries.length > 0 || props.folder !== ""}
      fallback={<EmptyState title="No scratch files yet" description={ABOUT} />}
    >
      <nav class="doc-list" aria-label="Scratch files">
        <Show when={props.folder !== ""}>
          <a href={scratchHref({ folder: parentOf(props.folder) })}>../</a>
        </Show>
        <For each={list().entries}>
          {(entry) => {
            const path = () => join(props.folder, entry.name);
            const isFolder = () => entry.kind === "directory";
            return (
              <a
                href={scratchHref(isFolder() ? { folder: path() } : { file: path() })}
                class={{ "is-directory": isFolder() }}
                aria-current={path() === props.file ? "page" : undefined}
                title={`${isFolder() ? "" : `${formatSize(entry.size)}, `}${formatMinute(entry.modifiedAt, timeZone())}`}
              >
                {entry.name}
                {isFolder() ? "/" : ""}
              </a>
            );
          }}
        </For>
      </nav>
    </Show>
  );
}

/** What is next to a folder without an open file: its own actions. */
function FolderPanel(props: { folder: string; onChange: () => void }) {
  return (
    <Show when={props.folder !== ""} fallback={<p class="muted">Open a file, or make one.</p>}>
      <section class="readme" aria-label={props.folder}>
        <h2>{props.folder}/</h2>
        <MoveAndDelete path={props.folder} isFolder onChange={props.onChange} />
      </section>
    </Show>
  );
}

function FileViewer(props: { path: string; onChange: () => void; reads: number }) {
  const file = createRemote<ScratchFile>(
    () => `/api/scratch/file?${withPath(props.path)}&read=${props.reads}`,
  );
  const [draft, setDraft] = createSignal<string | null>(null);
  const raw = () => apiPath(`/api/scratch/raw?${withPath(props.path)}&read=${props.reads}`);
  const isImage = () => file().mediaType.startsWith("image/");

  async function save(body: string): Promise<void> {
    const sent = { body, revision: file().revision };
    await sendJson("PUT", `/api/scratch/file?${withPath(props.path)}`, sent);
    setDraft(null);
    props.onChange();
  }

  return (
    <section class="readme" aria-label={props.path}>
      <h2>{props.path}</h2>
      <p class="muted">
        {formatSize(file().size)}, changed {formatMinute(file().modifiedAt, timeZone())}
      </p>
      <Show
        when={draft() === null}
        fallback={
          <TextSettingEditor
            label={props.path}
            placeholder=""
            body={draft() ?? ""}
            onInput={setDraft}
            onSave={() => save(draft() ?? "")}
            onCancel={() => setDraft(null)}
          />
        }
      >
        <Show
          when={!isImage()}
          fallback={
            <p class="preview">
              <img src={raw()} alt={props.path} />
            </p>
          }
        >
          <Show
            when={file().isText}
            fallback={
              <p>
                It is not text. <a href={raw()}>Open it</a>, or find it in .localhub/scratch/.
              </p>
            }
          >
            <Show
              when={file().bodyHtml}
              fallback={<pre class="readme-text" innerHTML={file().lines.join("\n")} />}
            >
              {(html) => <div class="prose" innerHTML={html()} />}
            </Show>
          </Show>
        </Show>
        <p class="row-actions">
          <Show when={file().isText}>
            <Button onClick={() => setDraft(file().body)}>Edit</Button>
          </Show>
          <MoveAndDelete path={props.path} isFolder={false} onChange={props.onChange} />
        </p>
      </Show>
    </section>
  );
}

/** Rename or move, and delete, then go where it is now. */
function MoveAndDelete(props: { path: string; isFolder: boolean; onChange: () => void }) {
  const navigate = useNavigate();
  const [isMoving, setIsMoving] = createSignal(false);
  const [isDeleting, setIsDeleting] = createSignal(false);
  const what = () => (props.isFolder ? "folder" : "file");
  const hrefOf = (path: string) => scratchHref(props.isFolder ? { folder: path } : { file: path });
  return (
    <>
      <Button onClick={() => setIsMoving(true)}>Rename or move</Button>
      <Button variant="danger" onClick={() => setIsDeleting(true)}>
        Delete
      </Button>
      <PathDialog
        open={isMoving()}
        title={`Rename or move the ${what()}`}
        label="New path"
        initial={props.path}
        submitLabel="Move"
        onSave={async (path) => {
          await sendJson("POST", "/api/scratch/move", { from: props.path, to: path });
          props.onChange();
          navigate(hrefOf(path));
        }}
        onClose={() => setIsMoving(false)}
      />
      <ConfirmDialog
        open={isDeleting()}
        title={`Delete ${props.path}?`}
        confirmLabel="Delete"
        variant="danger"
        onConfirm={async () => {
          const recursive = props.isFolder ? "&recursive=1" : "";
          await sendJson("DELETE", `/api/scratch?${withPath(props.path)}${recursive}`);
          props.onChange();
          navigate(scratchHref({ folder: parentOf(props.path) }));
        }}
        onClose={() => setIsDeleting(false)}
      >
        <p>
          {props.isFolder
            ? "The folder and everything in it are deleted. They cannot be restored."
            : "The file is deleted. It cannot be restored."}
        </p>
      </ConfirmDialog>
    </>
  );
}

function SearchResults(props: { query: string; reads: number }) {
  const found = createRemote<{ hits: ScratchHit[] }>(
    () => `/api/scratch/search?${new URLSearchParams({ q: props.query })}&read=${props.reads}`,
  );
  return (
    <Show
      when={found().hits.length > 0}
      fallback={<EmptyState title={`Nothing has “${props.query}”`} />}
    >
      <ul class="file-list scratch-hits" aria-label="Search results">
        <For each={found().hits}>
          {(hit) => (
            <li>
              <a href={scratchHref({ file: hit.path })}>
                <code>
                  {hit.path}
                  {hit.line === null ? "" : `:${hit.line}`}
                </code>
                <Show when={hit.text}>{(text) => <span class="muted"> {text()}</span>}</Show>
              </a>
            </li>
          )}
        </For>
      </ul>
    </Show>
  );
}

interface PathDialogProps {
  open: boolean;
  title: string;
  label: string;
  initial: string;
  submitLabel: string;
  /** The dialog closes when it succeeds and shows the error when it fails. */
  onSave: (path: string) => Promise<void>;
  onClose: () => void;
}

/** Asks for a path in .localhub/scratch/. Each opening starts from `initial`. */
function PathDialog(props: PathDialogProps) {
  const [path, setPath] = createSignal(() => props.initial);
  const isEmpty = () => path().trim() === "" || path().trim() === props.initial;
  return (
    <ConfirmDialog
      open={props.open}
      title={props.title}
      confirmLabel={props.submitLabel}
      isDisabled={isEmpty()}
      onConfirm={() => props.onSave(path().trim())}
      onClose={() => {
        setPath(props.initial);
        props.onClose();
      }}
    >
      <TextField
        label={props.label}
        hint="Inside .localhub/scratch/; missing folders are made"
        value={path()}
        onInput={setPath}
      />
    </ConfirmDialog>
  );
}

function NewFileDialog(props: {
  open: boolean;
  folder: string;
  onDone: (path: string) => void;
  onClose: () => void;
}) {
  return (
    <Dialog open={props.open} onClose={() => props.onClose()}>
      <Show when={props.open}>
        <NewFileForm {...props} />
      </Show>
    </Dialog>
  );
}

function NewFileForm(props: {
  folder: string;
  onDone: (path: string) => void;
  onClose: () => void;
}) {
  const task = createTask();
  const [path, setPath] = createSignal(props.folder === "" ? "" : `${props.folder}/`);
  const [body, setBody] = createSignal("");
  const isEmpty = () => path().trim() === "" || path().endsWith("/");

  async function save(): Promise<void> {
    if (isEmpty()) return;
    const target = path().trim();
    const isDone = await task.run(() =>
      sendJson("PUT", `/api/scratch/file?${withPath(target)}`, { body: body() }),
    );
    if (!isDone) return;
    props.onClose();
    props.onDone(target);
  }

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        void save();
      }}
      onKeyDown={(event) => {
        if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return;
        event.preventDefault();
        void save();
      }}
    >
      <DialogHeader>New file</DialogHeader>
      <DialogBody class="pattern-form">
        <TextField
          label="Path"
          hint="Such as notes/plan.md; missing folders are made"
          value={path()}
          onInput={setPath}
        />
        <TextArea label="Text" rows={10} value={body()} onInput={setBody} />
        <ErrorText message={task.error()} />
      </DialogBody>
      <DialogFooter>
        <Button onClick={() => props.onClose()}>Cancel</Button>
        <Button type="submit" variant="primary" disabled={isEmpty()} loading={task.isBusy()}>
          Make file
        </Button>
      </DialogFooter>
    </form>
  );
}
