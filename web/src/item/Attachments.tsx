import { createMemo, createSignal, Errored, For, Loading, Match, Show, Switch } from "solid-js";
import { errorMessage, getJson } from "../api/client.ts";
import type { Attachment, AttachmentPreview } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { MARKDOWN_VIEWS } from "../components/markdownViews.ts";
import { formatSize } from "../format.ts";
import { Button, SegmentedControl, Skeleton } from "../ui";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { createTask } from "./createTask.ts";
import { FileButton } from "./FileButton.tsx";
import { useItem } from "./ItemContext.ts";
import { previewKind, SVG } from "./previewKind.ts";

export function Attachments() {
  const { item, attach } = useItem();
  const upload = createTask();

  const addFiles = (files: readonly File[]) =>
    void upload.run(async () => {
      for (const file of files) await attach(file);
    });

  return (
    <section class="attachments">
      <div class="section-bar">
        <h2>Attachments</h2>
        <Show when={item.attachments.length === 0}>
          <span class="muted">None</span>
        </Show>
        <Show when={!item.isDeleted}>
          <FileButton isBusy={upload.isBusy()} onPick={addFiles} />
        </Show>
      </div>
      <ErrorText message={upload.error()} />
      <Show when={item.attachments.length > 0}>
        <ul>
          <For each={item.attachments}>{(attachment) => <AttachmentRow file={attachment} />}</For>
        </ul>
      </Show>
    </section>
  );
}

function AttachmentRow(props: { file: Attachment }) {
  const { item, isOwn, detach } = useItem();
  const [isOpen, setIsOpen] = createSignal(false);
  const [isDeleting, setIsDeleting] = createSignal(false);
  return (
    <li>
      <div class="attachment-bar">
        <span class="attachment-name">{props.file.name}</span>
        <span class="muted">{formatSize(props.file.size)}</span>
        <span class="actions">
          <Show when={previewKind(props.file.mediaType) !== "none"}>
            <Button
              size="sm"
              variant="ghost"
              aria-expanded={isOpen() ? "true" : "false"}
              onClick={() => setIsOpen((open) => !open)}
            >
              {isOpen() ? "Hide" : "View"}
            </Button>
          </Show>
          <a
            class="so-button so-button--ghost so-button--sm"
            href={`${props.file.url}?download`}
            download
          >
            Download
          </a>
          <Show when={!item.isDeleted && isOwn(props.file.author)}>
            <Button size="sm" variant="ghost" onClick={() => setIsDeleting(true)}>
              Delete
            </Button>
          </Show>
        </span>
      </div>
      <Show when={isOpen()}>
        <Preview file={props.file} />
      </Show>
      <ConfirmDialog
        open={isDeleting()}
        title={`Delete ${props.file.name}?`}
        confirmLabel="Delete"
        variant="danger"
        onConfirm={() => detach(props.file)}
        onClose={() => setIsDeleting(false)}
      >
        <p>The file cannot be restored.</p>
      </ConfirmDialog>
    </li>
  );
}

function Preview(props: { file: Attachment }) {
  return (
    <div class="preview">
      <Switch>
        <Match when={previewKind(props.file.mediaType) === "image"}>
          <img
            class={{ svg: props.file.mediaType === SVG }}
            src={props.file.url}
            alt={props.file.name}
          />
        </Match>
        <Match when={previewKind(props.file.mediaType) === "video"}>
          <video src={props.file.url} controls />
        </Match>
        <Match when={previewKind(props.file.mediaType) === "audio"}>
          <audio src={props.file.url} controls />
        </Match>
        <Match when={previewKind(props.file.mediaType) === "pdf"}>
          <iframe src={props.file.url} title={props.file.name} />
        </Match>
        <Match when={previewKind(props.file.mediaType) === "text"}>
          <Errored fallback={(error) => <ErrorText message={errorMessage(error())} />}>
            <Loading fallback={<Skeleton height="6rem" />}>
              <TextPreview id={props.file.id} />
            </Loading>
          </Errored>
        </Match>
      </Switch>
    </div>
  );
}

function TextPreview(props: { id: number }) {
  const preview = createMemo(() =>
    getJson<AttachmentPreview>(`/api/attachments/${props.id}/preview`),
  );
  const [view, setView] = createSignal("formatted");
  const formatted = () => (view() === "formatted" ? preview().bodyHtml : null);
  return (
    <>
      <Show when={preview().bodyHtml !== null}>
        <SegmentedControl
          size="sm"
          label="View"
          value={view()}
          options={MARKDOWN_VIEWS}
          onChange={setView}
        />
      </Show>
      <Show
        when={formatted() !== null}
        fallback={
          <pre class="source">
            <code innerHTML={preview().sourceHtml} />
          </pre>
        }
      >
        <div class="prose" innerHTML={formatted() ?? ""} />
      </Show>
    </>
  );
}
