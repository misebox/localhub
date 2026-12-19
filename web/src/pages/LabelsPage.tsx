import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { LabelColor, LabelEntry, LabelList } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { LabelChip } from "../components/LabelChip.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { createTask } from "../item/createTask.ts";
import { listHref } from "../lists/listQuery.ts";
import { to } from "../project.ts";
import {
  Button,
  Dialog,
  DialogBody,
  DialogFooter,
  DialogHeader,
  EmptyState,
  SelectInput,
  Skeleton,
  TextField,
  TextFieldInput,
} from "../ui";

export function LabelsPage() {
  const list = createRemote<LabelList>(() => "/api/labels");
  const [isAdding, setIsAdding] = createSignal(false);
  return (
    <>
      <SettingsHeader tab="Labels" />
      <p class="muted">
        Names of your own to group issues. A label is made here, or the first time an issue gets it,
        on the page of the issue or with <code>lh issue label</code>.
      </p>
      <Loading fallback={<Skeleton height="12rem" />}>
        <Show
          when={list().labels.length < list().maxCount}
          fallback={<p class="muted">A project can have {list().maxCount} labels at most.</p>}
        >
          <p>
            <Button variant="primary" onClick={() => setIsAdding(true)}>
              Add label
            </Button>
          </p>
        </Show>
        <AddLabelDialog
          open={isAdding()}
          maxName={list().maxName}
          onClose={() => setIsAdding(false)}
        />
        <Show when={list().labels.length > 0} fallback={<EmptyState title="No labels yet" />}>
          <p class="muted">
            {list().labels.length} of {list().maxCount} labels
          </p>
          <ul class="label-rows">
            <For each={list().labels} keyed={(label: LabelEntry) => label.name}>
              {(label) => <LabelRow label={label()} colors={list().colors} />}
            </For>
          </ul>
        </Show>
      </Loading>
    </>
  );
}

/** A new label gets the color that the fewest labels have; its row changes it. */
function AddLabelDialog(props: { open: boolean; maxName: number; onClose: () => void }) {
  return (
    <Dialog open={props.open} onClose={() => props.onClose()} size="sm">
      <Show when={props.open}>
        <AddLabelForm maxName={props.maxName} onClose={() => props.onClose()} />
      </Show>
    </Dialog>
  );
}

function AddLabelForm(props: { maxName: number; onClose: () => void }) {
  const task = createTask();
  const [name, setName] = createSignal("");
  const isEmpty = () => name().trim() === "";

  async function add(): Promise<void> {
    if (isEmpty()) return;
    if (await task.run(() => sendJson("POST", "/api/labels", { name: name().trim() }))) {
      props.onClose();
    }
  }

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        void add();
      }}
    >
      <DialogHeader>Add a label</DialogHeader>
      <DialogBody>
        <TextField
          label="Name"
          hint={`Up to ${props.maxName} characters`}
          value={name()}
          onInput={setName}
        />
        <ErrorText message={task.error()} />
      </DialogBody>
      <DialogFooter>
        <Button onClick={() => props.onClose()}>Cancel</Button>
        <Button type="submit" variant="primary" disabled={isEmpty()} loading={task.isBusy()}>
          Add label
        </Button>
      </DialogFooter>
    </form>
  );
}

/** One label: rename it, give it another color or delete it. */
function LabelRow(props: { label: LabelEntry; colors: readonly LabelColor[] }) {
  const task = createTask();
  const [name, setName] = createSignal(() => props.label.name);
  const [isDeleting, setIsDeleting] = createSignal(false);
  const path = () => `/api/labels?${new URLSearchParams({ name: props.label.name })}`;
  const change = (body: { name?: string; color?: LabelColor }) =>
    void task.run(() => sendJson("PATCH", path(), body));
  const isRenamed = () => name().trim() !== "" && name().trim() !== props.label.name;
  return (
    <li>
      <span class="row-actions">
        <LabelChip name={props.label.name} color={props.label.color} />
        <a href={to(listHref("issue", { state: "all", labels: [props.label.name] }))}>
          {props.label.issueCount} {props.label.issueCount === 1 ? "issue" : "issues"}
        </a>
      </span>
      <form
        class="row-actions"
        onSubmit={(event) => {
          event.preventDefault();
          if (isRenamed()) change({ name: name() });
        }}
      >
        <TextFieldInput
          size="sm"
          aria-label={`Name of ${props.label.name}`}
          value={name()}
          onInput={setName}
        />
        <Button size="sm" type="submit" disabled={!isRenamed() || task.isBusy()}>
          Rename
        </Button>
        <SelectInput
          aria-label={`Color of ${props.label.name}`}
          size="sm"
          value={props.label.color}
          options={props.colors.map((color) => ({ value: color, label: color }))}
          disabled={task.isBusy()}
          onChange={(color) => change({ color })}
        />
        <Button size="sm" variant="ghost" onClick={() => setIsDeleting(true)}>
          Delete
        </Button>
      </form>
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
          It is taken off {props.label.issueCount}{" "}
          {props.label.issueCount === 1 ? "issue" : "issues"}. The issues stay.
        </p>
      </ConfirmDialog>
    </li>
  );
}
