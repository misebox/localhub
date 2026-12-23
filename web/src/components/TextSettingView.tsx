import { createSignal, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { TextSetting } from "../api/types.ts";
import { createTask } from "../item/createTask.ts";
import { Button, Skeleton, TextArea } from "../ui";
import { CopyButton } from "./CopyButton.tsx";
import { ErrorText } from "./ErrorText.tsx";

interface TextSettingViewProps {
  /** Read with GET and saved with PUT. */
  path: string;
  /** What it is, such as "Policy". */
  label: string;
  placeholder: string;
  emptyText: string;
  writeLabel: string;
}

/** A Markdown text of the project that is shown, and edited as a whole. */
export function TextSettingView(props: TextSettingViewProps) {
  const remote = createRemote<TextSetting>(() => props.path);
  /** The text being edited, and the revision it comes from. */
  const [draft, setDraft] = createSignal<Pick<TextSetting, "body" | "revision"> | null>(null);
  /** Shown until the page has read the saved one. */
  const [saved, setSaved] = createSignal<TextSetting | null>(() => {
    remote();
    return null;
  });
  const shown = () => saved() ?? remote();

  async function save({ body, revision }: Pick<TextSetting, "body" | "revision">): Promise<void> {
    setSaved(await sendJson<TextSetting>("PUT", props.path, { body, revision }));
    setDraft(null);
  }

  return (
    <Loading fallback={<Skeleton height="12rem" />}>
      <Show
        when={draft()}
        fallback={
          <>
            <Show when={shown().body !== ""} fallback={<p>{props.emptyText}</p>}>
              <div class="prose" innerHTML={shown().bodyHtml} />
            </Show>
            <p class="row-actions">
              <Button onClick={() => setDraft({ ...shown() })}>
                {shown().body === "" ? props.writeLabel : "Edit"}
              </Button>
              <Show when={shown().body !== ""}>
                <CopyButton text={() => shown().body} label={`the ${props.label.toLowerCase()}`} />
              </Show>
            </p>
          </>
        }
      >
        {(current) => (
          <TextSettingEditor
            label={props.label}
            placeholder={props.placeholder}
            body={current().body}
            onInput={(body) => setDraft({ ...current(), body })}
            onSave={() => save(current())}
            onCancel={() => setDraft(null)}
          />
        )}
      </Show>
    </Loading>
  );
}

interface TextSettingEditorProps {
  label: string;
  placeholder: string;
  body: string;
  onInput: (body: string) => void;
  onSave: () => Promise<void>;
  onCancel: () => void;
}

/** A textarea for a whole text, saved with the button or with Ctrl/Cmd+Enter. */
export function TextSettingEditor(props: TextSettingEditorProps) {
  const task = createTask();
  const save = () => void task.run(() => props.onSave());
  return (
    <form
      class="composer is-in-place"
      onSubmit={(event) => {
        event.preventDefault();
        save();
      }}
    >
      <TextArea
        ref={(element: HTMLTextAreaElement) => queueMicrotask(() => element.focus())}
        aria-label={props.label}
        placeholder={props.placeholder}
        rows={12}
        value={props.body}
        onInput={props.onInput}
        onKeyDown={(event) => {
          if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return;
          event.preventDefault();
          save();
        }}
      />
      <ErrorText message={task.error()} />
      <div class="form-bar">
        <Button type="submit" variant="primary" loading={task.isBusy()}>
          Save
        </Button>
        <Button onClick={() => props.onCancel()}>Cancel</Button>
      </div>
    </form>
  );
}
