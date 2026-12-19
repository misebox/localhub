import { createSignal, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Policy } from "../api/types.ts";
import { CopyButton } from "../components/CopyButton.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { createTask } from "../item/createTask.ts";
import { Button, Skeleton, TextArea } from "../ui";

export function PolicyPage() {
  const policy = createRemote<Policy>(() => "/api/policy");
  /** The text being edited, and the revision it comes from. */
  const [draft, setDraft] = createSignal<Pick<Policy, "body" | "revision"> | null>(null);
  /** Shown until the page has read the saved one. */
  const [saved, setSaved] = createSignal<Policy | null>(() => {
    policy();
    return null;
  });
  const shown = () => saved() ?? policy();

  async function save({ body, revision }: Pick<Policy, "body" | "revision">): Promise<void> {
    setSaved(await sendJson<Policy>("PUT", "/api/policy", { body, revision }));
    setDraft(null);
  }

  return (
    <>
      <SettingsHeader tab="Policy" />
      <p class="muted">
        Rules for all work in this project. Claude Code reads them when it starts.
      </p>
      <Loading fallback={<Skeleton height="12rem" />}>
        <Show
          when={draft()}
          fallback={
            <>
              <Show when={shown().body !== ""} fallback={<p>There are no rules yet.</p>}>
                <div class="prose" innerHTML={shown().bodyHtml} />
              </Show>
              <p class="row-actions">
                <Button onClick={() => setDraft({ ...shown() })}>
                  {shown().body === "" ? "Write rules" : "Edit"}
                </Button>
                <Show when={shown().body !== ""}>
                  <CopyButton text={() => shown().body} label="the policy" />
                </Show>
              </p>
            </>
          }
        >
          {(current) => (
            <PolicyEditor
              body={current().body}
              onInput={(body) => setDraft({ ...current(), body })}
              onSave={() => save(current())}
              onCancel={() => setDraft(null)}
            />
          )}
        </Show>
      </Loading>
    </>
  );
}

interface PolicyEditorProps {
  body: string;
  onInput: (body: string) => void;
  onSave: () => Promise<void>;
  onCancel: () => void;
}

function PolicyEditor(props: PolicyEditorProps) {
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
        aria-label="Policy"
        placeholder="Markdown, such as a list of rules"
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
