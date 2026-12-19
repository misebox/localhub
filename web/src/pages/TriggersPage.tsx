import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import {
  TRIGGER_EVENTS,
  type Command,
  type Trigger,
  type TriggerEvent,
  type TriggerFields,
  type Triggers,
} from "../api/types.ts";
import { commandHref, parseLines } from "../commands/runs.ts";
import { PageForm } from "../components/PageForm.tsx";
import { ProjectHeader } from "../components/ProjectHeader.tsx";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import {
  Alert,
  Button,
  Checkbox,
  EmptyState,
  Select,
  SelectInput,
  Skeleton,
  Table,
  TextArea,
  TextField,
  type Column,
} from "../ui";

const EVENT_HINTS: Record<TriggerEvent, string> = {
  pushed: "A branch gets new commits, while lh serve runs",
  proposal: "A proposal is made or its branch gets new commits",
  approved: "The newest commit of a proposal is approved",
  merged: "A proposal is merged; it runs on the merge commit",
  closed: "A proposal is closed without a merge",
};

const listOrAll = (patterns: readonly string[]) =>
  patterns.length > 0 ? <code>{patterns.join(" ")}</code> : <span class="muted">all</span>;

const pathOf = (name: string) => `/api/triggers/${encodeURIComponent(name)}`;

export function TriggersPage() {
  const triggers = createRemote<Triggers>(() => "/api/triggers");
  const list = createRemote<{ commands: Command[] }>(() => "/api/commands");
  const names = () => list().commands.map((command) => command.name);
  const [editing, setEditing] = createSignal<string | null>(null);
  const [isAdding, setIsAdding] = createSignal(false);
  const [isDeleting, setIsDeleting] = createSignal(false);
  const edited = () => triggers().triggers.find((trigger) => trigger.name === editing());
  const startAdding = () => {
    setEditing(null);
    setIsAdding(true);
  };
  const startEditing = (name: string) => {
    setIsAdding(false);
    setEditing(name);
  };

  const columns: Column<Trigger>[] = [
    { key: "name", header: "Name", nowrap: true },
    {
      key: "event",
      header: "On",
      nowrap: true,
      render: (_, trigger) => (
        <span class="row-actions">
          {trigger.event}
          <Show when={trigger.isRequired}>
            <span class="tag">required</span>
          </Show>
        </span>
      ),
    },
    { key: "branches", header: "Branches", render: (_, { branches }) => listOrAll(branches) },
    { key: "paths", header: "Paths", render: (_, { paths }) => listOrAll(paths) },
    {
      key: "commands",
      header: "Commands",
      render: (_, { commands }) => (
        <For each={commands}>
          {(name, index) => (
            <>
              {index() > 0 ? ", " : ""}
              <a href={commandHref(name)}>{name}</a>
            </>
          )}
        </For>
      ),
    },
    {
      key: "id",
      header: "",
      align: "end",
      render: (_, { name }) => (
        <Button size="sm" variant="ghost" onClick={() => startEditing(name)}>
          Edit
        </Button>
      ),
    },
  ];

  return (
    <>
      <ProjectHeader tab="Triggers" />
      <Alert variant="warning">
        The triggers run code that an agent may have written, without asking. Keep commands that
        hold production keys or passwords out of them.
      </Alert>
      <p class="muted">
        A trigger runs its commands in order in a worktree of lh when its event comes and the branch
        and the changed files match. It stops at the first command that fails.
      </p>
      <Loading fallback={<Skeleton height="16rem" />}>
        <Show
          when={triggers().triggers.length < triggers().maxCount}
          fallback={<p class="muted">A project can have {triggers().maxCount} triggers at most.</p>}
        >
          <Show when={!isAdding()}>
            <p>
              <Button onClick={startAdding}>Add trigger</Button>
            </p>
          </Show>
        </Show>
        <Show when={isAdding()}>
          <h2>Add a trigger</h2>
          <TriggerForm
            names={names()}
            submitLabel="Add trigger"
            onSave={async (fields) => {
              await sendJson("POST", "/api/triggers", fields);
              setIsAdding(false);
            }}
          />
          <p>
            <Button variant="ghost" onClick={() => setIsAdding(false)}>
              Cancel
            </Button>
          </p>
        </Show>
        <Show
          when={triggers().triggers.length > 0}
          fallback={<EmptyState title="No triggers yet" />}
        >
          <Table aria-label="Triggers" columns={columns} data={triggers().triggers} />
        </Show>
        <Show when={edited()}>
          {(trigger) => (
            <>
              <h2>{trigger().name}</h2>
              <TriggerForm
                trigger={trigger()}
                names={names()}
                submitLabel="Save trigger"
                onSave={async (fields) => {
                  await sendJson("PATCH", pathOf(trigger().name), fields);
                  setEditing(null);
                }}
              />
              <p class="row-actions">
                <Button variant="danger" onClick={() => setIsDeleting(true)}>
                  Delete trigger
                </Button>
                <Button variant="ghost" onClick={() => setEditing(null)}>
                  Cancel
                </Button>
              </p>
              <ConfirmDialog
                open={isDeleting()}
                title={`Delete ${trigger().name}?`}
                confirmLabel="Delete trigger"
                variant="danger"
                onConfirm={async () => {
                  await sendJson("DELETE", pathOf(trigger().name));
                  setIsDeleting(false);
                  setEditing(null);
                }}
                onClose={() => setIsDeleting(false)}
              >
                <p>Its running jobs go on to the end. Their runs and logs stay.</p>
              </ConfirmDialog>
            </>
          )}
        </Show>
      </Loading>
    </>
  );
}

interface TriggerFormProps {
  trigger?: Trigger;
  names: readonly string[];
  submitLabel: string;
  onSave: (fields: TriggerFields) => Promise<void>;
}

function TriggerForm(props: TriggerFormProps) {
  const [name, setName] = createSignal(() => props.trigger?.name ?? "");
  const [event, setEvent] = createSignal<TriggerEvent>(() => props.trigger?.event ?? "proposal");
  const [branches, setBranches] = createSignal(() => (props.trigger?.branches ?? []).join("\n"));
  const [paths, setPaths] = createSignal(() => (props.trigger?.paths ?? []).join("\n"));
  const [selected, setSelected] = createSignal(() => [...(props.trigger?.commands ?? [])]);
  const [isRequired, setIsRequired] = createSignal(() => props.trigger?.isRequired ?? false);
  const [adding, setAdding] = createSignal("");
  const others = () => props.names.filter((other) => !selected().includes(other));

  const move = (index: number, by: number) => {
    const next = [...selected()];
    const [moved] = next.splice(index, 1);
    if (moved !== undefined) next.splice(index + by, 0, moved);
    setSelected(next);
  };

  return (
    <PageForm
      submitLabel={props.submitLabel}
      isDisabled={name().trim() === "" || selected().length === 0}
      onSubmit={() =>
        props.onSave({
          name: name().trim(),
          event: event(),
          branches: parseLines(branches()),
          paths: parseLines(paths()),
          commands: selected(),
          isRequired: event() === "proposal" && isRequired(),
        })
      }
    >
      <TextField
        label="Name"
        hint="Letters, digits, _, . and -, starting with a letter or a digit"
        value={name()}
        onInput={setName}
      />
      <Select
        label="Event"
        hint={EVENT_HINTS[event()]}
        value={event()}
        options={TRIGGER_EVENTS.map((value) => ({ value, label: value }))}
        onChange={setEvent}
      />
      <TextArea
        label="Branches"
        hint={
          event() === "pushed"
            ? "Patterns of the branch, one a line; empty for all"
            : "Patterns of the base branch of the proposal, one a line; empty for all"
        }
        rows={2}
        value={branches()}
        onInput={setBranches}
      />
      <TextArea
        label="Paths"
        hint="Patterns of the changed files, one a line; empty for all. It runs when one file matches."
        rows={2}
        value={paths()}
        onInput={setPaths}
      />
      <div class="muted">
        <p>
          <code>*</code> is the files right in a folder, <code>**</code> everything under it. A
          leading <code>!</code> excludes. A lower line wins.
        </p>
        <pre>
          <code>{"src/**\n!src/**/*.test.ts"}</code>
        </pre>
      </div>
      <p>Commands, in order</p>
      <Show when={selected().length > 0} fallback={<p class="muted">No commands</p>}>
        <ol>
          <For each={selected()} keyed={false}>
            {(command, index) => (
              <li>
                <span class="row-actions">
                  <a href={commandHref(command())}>{command()}</a>
                  <Button
                    size="sm"
                    variant="ghost"
                    disabled={index === 0}
                    onClick={() => move(index, -1)}
                  >
                    Up
                  </Button>
                  <Button
                    size="sm"
                    variant="ghost"
                    disabled={index === selected().length - 1}
                    onClick={() => move(index, 1)}
                  >
                    Down
                  </Button>
                  <Button
                    size="sm"
                    variant="ghost"
                    onClick={() => setSelected(selected().filter((other) => other !== command()))}
                  >
                    Remove
                  </Button>
                </span>
              </li>
            )}
          </For>
        </ol>
      </Show>
      <Show when={others().length > 0}>
        <span class="row-actions">
          <SelectInput
            aria-label="Command to add"
            size="sm"
            value={adding()}
            placeholder="Command"
            options={others().map((other) => ({ value: other, label: other }))}
            onChange={setAdding}
          />
          <Button
            size="sm"
            disabled={adding() === ""}
            onClick={() => {
              setSelected([...selected(), adding()]);
              setAdding("");
            }}
          >
            Add
          </Button>
        </span>
      </Show>
      <Show when={event() === "proposal"}>
        <Checkbox
          label="Required: a proposal is merged only when this passed on its newest commit"
          checked={isRequired()}
          onChange={setIsRequired}
        />
      </Show>
    </PageForm>
  );
}
