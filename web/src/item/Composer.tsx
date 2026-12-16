import { createSignal, flush, Show } from "solid-js";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button, TextArea } from "../ui";
import { createTask } from "./createTask.ts";
import { FileButton } from "./FileButton.tsx";
import { useItem } from "./ItemContext.ts";

interface ComposerProps {
  label: string;
  submitLabel: string;
  /** The text to start with. */
  text?: string;
  rows?: number;
  autofocus?: boolean;
  canBeEmpty?: boolean;
  /** A failed promise keeps the text and shows the error. */
  onSubmit: (text: string) => Promise<void>;
  onCancel?: () => void;
}

/** A text with files: picked, dropped or pasted ones are attached and linked at the cursor. */
export function Composer(props: ComposerProps) {
  const { attach } = useItem();
  const [text, setText] = createSignal(() => props.text ?? "");
  const submission = createTask();
  const upload = createTask();
  let field: HTMLTextAreaElement | undefined;

  const isSubmittable = () =>
    !upload.isBusy() && (props.canBeEmpty === true || text().trim() !== "");

  async function submit(): Promise<void> {
    if (!isSubmittable()) return;
    if (await submission.run(() => props.onSubmit(text()))) setText(props.text ?? "");
  }

  function insert(snippet: string): void {
    const at = field?.selectionEnd ?? text().length;
    const before = text().slice(0, at);
    const gap = before === "" || before.endsWith("\n") ? "" : "\n";
    setText(`${before}${gap}${snippet}\n${text().slice(at)}`);
    flush();
    const cursor = at + gap.length + snippet.length + 1;
    field?.setSelectionRange(cursor, cursor);
  }

  async function addFiles(files: readonly File[]): Promise<void> {
    await upload.run(async () => {
      for (const file of files) {
        const { name, url, mediaType } = await attach(file);
        insert(`${mediaType.startsWith("image/") ? "!" : ""}[${name}](${url})`);
      }
    });
    field?.focus();
  }

  return (
    <form
      class="composer"
      onSubmit={(event) => {
        event.preventDefault();
        void submit();
      }}
    >
      <TextArea
        ref={(element: HTMLTextAreaElement) => {
          field = element;
          if (props.autofocus) queueMicrotask(() => element.focus());
        }}
        aria-label={props.label}
        placeholder={props.label}
        rows={props.rows ?? 4}
        value={text()}
        onInput={setText}
        onKeyDown={(event) => {
          if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return;
          event.preventDefault();
          void submit();
        }}
        onDragOver={(event) => {
          if (event.dataTransfer?.types.includes("Files")) event.preventDefault();
        }}
        onDrop={(event) => {
          const files = [...(event.dataTransfer?.files ?? [])];
          if (files.length === 0) return;
          event.preventDefault();
          void addFiles(files);
        }}
        onPaste={(event) => {
          const files = [...(event.clipboardData?.files ?? [])];
          if (files.length === 0) return;
          event.preventDefault();
          void addFiles(files);
        }}
      />
      <ErrorText message={submission.error() ?? upload.error()} />
      <div class="composer-bar">
        <FileButton isBusy={upload.isBusy()} onPick={addFiles} />
        <Show when={props.onCancel}>
          {(cancel) => (
            <Button size="sm" onClick={() => cancel()()}>
              Cancel
            </Button>
          )}
        </Show>
        <Button
          type="submit"
          size="sm"
          variant="primary"
          disabled={!isSubmittable()}
          loading={submission.isBusy()}
        >
          {props.submitLabel}
        </Button>
      </div>
    </form>
  );
}
