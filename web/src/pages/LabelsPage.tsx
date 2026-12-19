import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { LabelColor, LabelEntry, LabelList } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { createTask } from "../item/createTask.ts";
import { listHref } from "../lists/listQuery.ts";
import { to } from "../project.ts";
import { Button, EmptyState, Skeleton, TextFieldInput } from "../ui";

export function LabelsPage() {
  const list = createRemote<LabelList>(() => "/api/labels");
  const mostUsed = () => Math.max(0, ...list().labels.map((label) => label.issueCount));
  return (
    <>
      <SettingsHeader tab="Labels" />
      <p class="muted">
        Names of your own to group issues. A label is made here, or the first time an issue gets it,
        on the page of the issue or with <code>lh issue label</code>.
      </p>
      <Loading fallback={<Skeleton height="12rem" />}>
        <div class="labels-head">
          <p class="muted">
            {list().labels.length} of {list().maxCount} labels
          </p>
          <Show
            when={list().labels.length < list().maxCount}
            fallback={<p class="muted">A project can have {list().maxCount} labels at most.</p>}
          >
            <AddLabelForm maxName={list().maxName} />
          </Show>
        </div>
        <Show when={list().labels.length > 0} fallback={<EmptyState title="No labels yet" />}>
          <ul class="label-table">
            <For each={list().labels} keyed={(label: LabelEntry) => label.name}>
              {(label) => (
                <LabelRow
                  label={label()}
                  colors={list().colors}
                  maxName={list().maxName}
                  mostUsed={mostUsed()}
                />
              )}
            </For>
          </ul>
        </Show>
      </Loading>
    </>
  );
}

/** A new label gets the color that the fewest labels have; its row changes it. */
function AddLabelForm(props: { maxName: number }) {
  const task = createTask();
  const [name, setName] = createSignal("");
  const isEmpty = () => name().trim() === "";

  async function add(): Promise<void> {
    if (isEmpty()) return;
    if (await task.run(() => sendJson("POST", "/api/labels", { name: name().trim() }))) {
      setName("");
    }
  }

  return (
    <form
      class="label-add"
      onSubmit={(event) => {
        event.preventDefault();
        void add();
      }}
    >
      <TextFieldInput
        size="sm"
        aria-label="Name of the new label"
        placeholder="New label"
        maxlength={props.maxName}
        value={name()}
        onInput={setName}
      />
      <Button
        size="sm"
        type="submit"
        variant="primary"
        disabled={isEmpty()}
        loading={task.isBusy()}
      >
        Add label
      </Button>
      <ErrorText message={task.error()} />
    </form>
  );
}

const issues = (count: number) => `${count} ${count === 1 ? "issue" : "issues"}`;
let nextPaletteId = 0;

/** One label: its color, its name and its issues. Each changes in place. */
function LabelRow(props: {
  label: LabelEntry;
  colors: readonly LabelColor[];
  maxName: number;
  mostUsed: number;
}) {
  const task = createTask();
  const [name, setName] = createSignal(() => props.label.name);
  const [isPicking, setIsPicking] = createSignal(false);
  const [isDeleting, setIsDeleting] = createSignal(false);
  let swatch: HTMLButtonElement | undefined;
  const paletteId = `label-colors-${nextPaletteId++}`;
  const path = () => `/api/labels?${new URLSearchParams({ name: props.label.name })}`;
  const change = (body: { name?: string; color?: LabelColor }) =>
    task.run(() => sendJson("PATCH", path(), body));
  const isRenamed = () => name().trim() !== "" && name().trim() !== props.label.name;
  const share = () => (props.mostUsed === 0 ? 0 : props.label.issueCount / props.mostUsed);
  const closePalette = () => {
    setIsPicking(false);
    swatch?.focus();
  };

  return (
    <li class={`label-row label-${props.label.color}`}>
      <button
        ref={(element) => {
          swatch = element;
        }}
        type="button"
        class="label-swatch"
        aria-label={`Color of ${props.label.name}: ${props.label.color}`}
        title={props.label.color}
        aria-expanded={isPicking() ? "true" : "false"}
        aria-controls={paletteId}
        onClick={() => setIsPicking(!isPicking())}
      />
      <form
        class="label-name"
        onSubmit={(event) => {
          event.preventDefault();
          if (isRenamed()) void change({ name: name().trim() });
        }}
      >
        <input
          class="label-name-input"
          aria-label={`Name of ${props.label.name}`}
          maxlength={props.maxName}
          value={name()}
          onInput={(event) => setName(event.currentTarget.value)}
          onKeyDown={(event) => {
            if (event.key === "Escape") setName(props.label.name);
          }}
        />
        <Show when={isRenamed()}>
          <Button size="sm" type="submit" loading={task.isBusy()}>
            Rename
          </Button>
        </Show>
      </form>
      <a
        class="label-usage"
        href={to(listHref("issue", { state: "all", labels: [props.label.name] }))}
      >
        <span class="label-bar" style={{ "--share": String(share()) }} aria-hidden="true" />
        {issues(props.label.issueCount)}
      </a>
      <Button
        size="sm"
        variant="ghost"
        class="label-delete"
        aria-label={`Delete ${props.label.name}`}
        onClick={() => setIsDeleting(true)}
      >
        Delete
      </Button>
      <Show when={isPicking()}>
        <div
          id={paletteId}
          class="label-palette"
          role="group"
          aria-label={`Color of ${props.label.name}`}
          onKeyDown={(event) => {
            if (event.key === "Escape") closePalette();
          }}
        >
          <For each={props.colors}>
            {(color) => (
              <button
                type="button"
                class={`label-swatch label-${color}`}
                aria-label={color}
                title={color}
                aria-pressed={color === props.label.color ? "true" : "false"}
                disabled={task.isBusy()}
                onClick={() => void change({ color })}
              />
            )}
          </For>
          <Button size="sm" variant="ghost" onClick={closePalette}>
            Done
          </Button>
        </div>
      </Show>
      <ErrorText message={task.error()} />
      <ConfirmDialog
        open={isDeleting()}
        title={`Delete the label ${props.label.name}?`}
        confirmLabel="Delete"
        variant="danger"
        onConfirm={() => sendJson("DELETE", path())}
        onClose={() => setIsDeleting(false)}
      >
        <p>
          <Show when={props.label.issueCount > 0} fallback="No issue has it.">
            It is taken off {issues(props.label.issueCount)}. The issues stay.
          </Show>
        </p>
      </ConfirmDialog>
    </li>
  );
}
