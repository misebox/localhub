import { createMemo, createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Pattern } from "../api/types.ts";
import { CopyButton } from "../components/CopyButton.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { formatCount } from "../format.ts";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { createTask } from "../item/createTask.ts";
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

type PatternFields = Pick<Pattern, "pattern" | "context">;

const pathOf = (id: string) => `/api/patterns/${encodeURIComponent(id)}`;

export function MemoryPage() {
  const memory = createRemote<{ patterns: Pattern[] }>(() => "/api/patterns");
  const [query, setQuery] = createSignal("");
  const [isAdding, setIsAdding] = createSignal(false);
  const found = createMemo(() => {
    const wanted = query().trim().toLowerCase();
    return memory().patterns.filter(({ id, pattern, context }) =>
      [id, pattern, context].some((text) => text.toLowerCase().includes(wanted)),
    );
  });

  return (
    <>
      <SettingsHeader tab="Memory" />
      <p class="muted">
        Notes of what was learned, written here or with <code>lh memory add</code>.
      </p>
      <p>
        <Button variant="primary" onClick={() => setIsAdding(true)}>
          Add pattern
        </Button>
      </p>
      <PatternDialog
        open={isAdding()}
        title="Add a pattern"
        submitLabel="Add pattern"
        onSave={(fields) => sendJson("POST", "/api/patterns", fields)}
        onClose={() => setIsAdding(false)}
      />
      <Loading fallback={<Skeleton height="12rem" />}>
        <Show
          when={memory().patterns.length > 0}
          fallback={<EmptyState title="Nothing is recorded yet" />}
        >
          <div class="listbar">
            <span class="muted">{formatCount(found().length, "pattern")}</span>
            <div class="filters">
              <SearchField
                aria-label="Search patterns"
                placeholder="Search patterns"
                value={query()}
                onInput={setQuery}
              />
            </div>
          </div>
          <Show when={found().length > 0} fallback={<EmptyState title="No patterns match" />}>
            <ul class="pattern-rows" aria-label="Patterns">
              <For each={found()} keyed={(pattern: Pattern) => pattern.id}>
                {(pattern) => <PatternRow pattern={pattern()} />}
              </For>
            </ul>
          </Show>
        </Show>
      </Loading>
    </>
  );
}

/** One pattern: copy, edit or delete it. */
function PatternRow(props: { pattern: Pattern }) {
  const [isEditing, setIsEditing] = createSignal(false);
  const [isDeleting, setIsDeleting] = createSignal(false);
  return (
    <li>
      <div class="row-actions">
        <span class="id">{props.pattern.id}</span>
        <span class="tag">{props.pattern.context}</span>
        <span class="muted">{props.pattern.addedOn}</span>
        <span class="actions">
          <CopyButton text={() => props.pattern.pattern} label={`pattern ${props.pattern.id}`} />
          <Button size="sm" variant="ghost" onClick={() => setIsEditing(true)}>
            Edit
          </Button>
          <Button size="sm" variant="ghost" onClick={() => setIsDeleting(true)}>
            Delete
          </Button>
        </span>
      </div>
      <p class="pattern">{props.pattern.pattern}</p>
      <PatternDialog
        open={isEditing()}
        pattern={props.pattern}
        title={`Edit pattern ${props.pattern.id}`}
        submitLabel="Save"
        onSave={(fields) => sendJson("PATCH", pathOf(props.pattern.id), fields)}
        onClose={() => setIsEditing(false)}
      />
      <ConfirmDialog
        open={isDeleting()}
        title={`Delete pattern ${props.pattern.id}?`}
        confirmLabel="Delete"
        variant="danger"
        onConfirm={() => sendJson("DELETE", pathOf(props.pattern.id))}
        onClose={() => setIsDeleting(false)}
      >
        <p class="pattern">{props.pattern.pattern}</p>
      </ConfirmDialog>
    </li>
  );
}

interface PatternDialogProps {
  open: boolean;
  /** The one being edited; none for a new one. */
  pattern?: Pattern;
  title: string;
  submitLabel: string;
  onSave: (fields: PatternFields) => Promise<unknown>;
  onClose: () => void;
}

/** Each opening starts from the saved fields, or empty ones for a new pattern. */
function PatternDialog(props: PatternDialogProps) {
  return (
    <Dialog open={props.open} onClose={() => props.onClose()}>
      <Show when={props.open}>
        <PatternForm {...props} />
      </Show>
    </Dialog>
  );
}

function PatternForm(props: PatternDialogProps) {
  const task = createTask();
  const [pattern, setPattern] = createSignal(props.pattern?.pattern ?? "");
  const [context, setContext] = createSignal(props.pattern?.context ?? "");
  const isEmpty = () => pattern().trim() === "";

  async function save(): Promise<void> {
    if (isEmpty()) return;
    const isDone = await task.run(() =>
      props.onSave({ pattern: pattern(), context: context().trim() }),
    );
    if (isDone) props.onClose();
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
      <DialogHeader>{props.title}</DialogHeader>
      <DialogBody class="pattern-form">
        <TextArea label="Pattern" rows={3} value={pattern()} onInput={setPattern} />
        <TextField
          label="Context"
          hint="Such as zig or test; empty for general"
          value={context()}
          onInput={setContext}
        />
        <ErrorText message={task.error()} />
      </DialogBody>
      <DialogFooter>
        <Button onClick={() => props.onClose()}>Cancel</Button>
        <Button type="submit" variant="primary" disabled={isEmpty()} loading={task.isBusy()}>
          {props.submitLabel}
        </Button>
      </DialogFooter>
    </form>
  );
}
