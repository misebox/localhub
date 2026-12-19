import { useNavigate, useParams } from "@solidjs/router";
import type { JSX } from "@solidjs/web";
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
import { JobSummary } from "../commands/JobSummary.tsx";
import { commandHref, parseLines } from "../commands/runs.ts";
import { PageForm } from "../components/PageForm.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { to } from "../project.ts";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import {
  Alert,
  Button,
  Checkbox,
  EmptyState,
  SelectInput,
  Skeleton,
  Table,
  TextArea,
  TextField,
  type Column,
} from "../ui";

const EVENT_HINTS: Record<TriggerEvent, string> = {
  proposal: "A proposal is made or its branch gets new commits",
  approved: "The newest commit of a proposal is approved",
  merged: "A proposal is merged; it runs on the merge commit",
  closed: "A proposal is closed without a merge",
};

const listOrAll = (patterns: readonly string[]) =>
  patterns.length > 0 ? <code>{patterns.join(" ")}</code> : <span class="muted">all</span>;

const pathOf = (name: string) => `/api/triggers/${encodeURIComponent(name)}`;

const triggerHref = (name: string) => to(`/settings/triggers/${encodeURIComponent(name)}`);
const LIST_HREF = "/settings/triggers";

const commandNames = () => {
  const list = createRemote<{ commands: Command[] }>(() => "/api/commands");
  return () => list().commands.map((command) => command.name);
};

export function TriggersPage() {
  const triggers = createRemote<Triggers>(() => "/api/triggers");

  const columns: Column<Trigger>[] = [
    {
      key: "name",
      header: "Name",
      nowrap: true,
      render: (_, { name }) => <a href={triggerHref(name)}>{name}</a>,
    },
    {
      key: "events",
      header: "On",
      nowrap: true,
      render: (_, trigger) => (
        <span class="row-actions">
          {trigger.events.join(", ")}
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
        <a class="so-button so-button--ghost so-button--sm" href={`${triggerHref(name)}/edit`}>
          Edit
        </a>
      ),
    },
  ];

  return (
    <>
      <SettingsHeader tab="Triggers" />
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
          <p>
            <a
              class="so-button so-button--primary so-button--md"
              href={to("/settings/triggers/new")}
            >
              Add trigger
            </a>
          </p>
        </Show>
        <Show
          when={triggers().triggers.length > 0}
          fallback={<EmptyState title="No triggers yet" />}
        >
          <Table aria-label="Triggers" columns={columns} data={triggers().triggers} />
        </Show>
      </Loading>
    </>
  );
}

function CancelLink(props: { href: string }) {
  return (
    <a class="so-button so-button--ghost so-button--md" href={props.href}>
      Cancel
    </a>
  );
}

export function NewTriggerPage() {
  const names = commandNames();
  const navigate = useNavigate();
  return (
    <>
      <SettingsHeader tab="Triggers" />
      <h2>Add a trigger</h2>
      <Loading fallback={<Skeleton height="16rem" />}>
        <TriggerForm
          names={names()}
          submitLabel="Add trigger"
          actions={<CancelLink href={to(LIST_HREF)} />}
          onSave={async (fields) => {
            await sendJson("POST", "/api/triggers", fields);
            navigate(to(LIST_HREF));
          }}
        />
      </Loading>
    </>
  );
}

/** The trigger named in the URL, with the newest job of it on the base branch. */
function readTrigger(name: () => string) {
  const triggers = createRemote<Triggers>(() => "/api/triggers");
  const wanted = () => name().toLowerCase();
  return {
    trigger: () => triggers().triggers.find((trigger) => trigger.name.toLowerCase() === wanted()),
    baseJob: () => triggers().baseJobs.find((job) => job.trigger.toLowerCase() === wanted()),
  };
}

function NoTrigger(props: { name: string }) {
  return (
    <EmptyState
      title={`There is no trigger ${props.name}`}
      action={<a href={to(LIST_HREF)}>Back to the triggers</a>}
    />
  );
}

export function TriggerPage() {
  const params = useParams<{ name: string }>();
  const found = readTrigger(() => params.name);
  const [isDeleting, setIsDeleting] = createSignal(false);
  return (
    <>
      <SettingsHeader tab="Triggers" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <Show when={found.trigger()} fallback={<NoTrigger name={params.name} />}>
          {(trigger) => (
            <>
              <div class="title-bar">
                <h2>{trigger().name}</h2>
                <span class="row-actions">
                  <a
                    class="so-button so-button--neutral so-button--md"
                    href={`${triggerHref(trigger().name)}/edit`}
                  >
                    Edit
                  </a>
                  <Button variant="danger" onClick={() => setIsDeleting(true)}>
                    Delete
                  </Button>
                </span>
              </div>
              <TriggerView trigger={trigger()} />
              <Show when={found.baseJob()}>
                {(job) => (
                  <>
                    <h2>Last job on the base branch</h2>
                    <JobSummary job={job()} />
                  </>
                )}
              </Show>
              <DeleteTriggerDialog
                name={trigger().name}
                open={isDeleting()}
                onClose={() => setIsDeleting(false)}
              />
            </>
          )}
        </Show>
      </Loading>
    </>
  );
}

export function EditTriggerPage() {
  const params = useParams<{ name: string }>();
  const navigate = useNavigate();
  const found = readTrigger(() => params.name);
  const names = commandNames();
  const [isDeleting, setIsDeleting] = createSignal(false);
  return (
    <>
      <SettingsHeader tab="Triggers" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <Show when={found.trigger()} fallback={<NoTrigger name={params.name} />}>
          {(trigger) => (
            <>
              <h2>Edit {trigger().name}</h2>
              <TriggerForm
                trigger={trigger()}
                names={names()}
                submitLabel="Save trigger"
                actions={
                  <>
                    <CancelLink href={triggerHref(trigger().name)} />
                    <Button class="is-end" variant="danger" onClick={() => setIsDeleting(true)}>
                      Delete trigger
                    </Button>
                  </>
                }
                onSave={async (fields) => {
                  await sendJson("PATCH", pathOf(trigger().name), fields);
                  navigate(triggerHref(fields.name ?? trigger().name));
                }}
              />
              <DeleteTriggerDialog
                name={trigger().name}
                open={isDeleting()}
                onClose={() => setIsDeleting(false)}
              />
            </>
          )}
        </Show>
      </Loading>
    </>
  );
}

function DeleteTriggerDialog(props: { name: string; open: boolean; onClose: () => void }) {
  const navigate = useNavigate();
  return (
    <ConfirmDialog
      open={props.open}
      title={`Delete ${props.name}?`}
      confirmLabel="Delete trigger"
      variant="danger"
      onConfirm={async () => {
        await sendJson("DELETE", pathOf(props.name));
        navigate(to(LIST_HREF));
      }}
      onClose={() => props.onClose()}
    >
      <p>Its running jobs go on to the end. Their runs and logs stay.</p>
    </ConfirmDialog>
  );
}

function TriggerView(props: { trigger: Trigger }) {
  return (
    <dl class="field-list">
      <dt>On</dt>
      <dd>{props.trigger.events.join(", ")}</dd>
      <dt>Branches</dt>
      <dd>{listOrAll(props.trigger.branches)}</dd>
      <dt>Paths</dt>
      <dd>{listOrAll(props.trigger.paths)}</dd>
      <dt>Commands, in order</dt>
      <dd>
        <ol>
          <For each={props.trigger.commands}>
            {(name) => (
              <li>
                <a href={commandHref(name)}>{name}</a>
              </li>
            )}
          </For>
        </ol>
      </dd>
      <dt>Required to merge</dt>
      <dd>{props.trigger.isRequired ? "Yes" : "No"}</dd>
    </dl>
  );
}

interface TriggerFormProps {
  trigger?: Trigger;
  names: readonly string[];
  submitLabel: string;
  actions: JSX.Element;
  onSave: (fields: TriggerFields) => Promise<void>;
}

function TriggerForm(props: TriggerFormProps) {
  const [name, setName] = createSignal(() => props.trigger?.name ?? "");
  const [events, setEvents] = createSignal<TriggerEvent[]>(() => [
    ...(props.trigger?.events ?? ["proposal"]),
  ]);
  const toggleEvent = (event: TriggerEvent, isOn: boolean) =>
    setEvents(TRIGGER_EVENTS.filter((e) => (e === event ? isOn : events().includes(e))));
  const [branches, setBranches] = createSignal(() => (props.trigger?.branches ?? []).join("\n"));
  const [paths, setPaths] = createSignal(() => (props.trigger?.paths ?? []).join("\n"));
  const [selected, setSelected] = createSignal(() => [...(props.trigger?.commands ?? [])]);
  const [adding, setAdding] = createSignal("");
  const others = () => props.names.filter((other) => !selected().includes(other));

  const move = (index: number, by: number) => {
    const next = [...selected()];
    const [moved] = next.splice(index, 1);
    if (moved !== undefined) next.splice(index + by, 0, moved);
    setSelected(next);
  };

  const orderColumns: Column<{ command: string; index: number }>[] = [
    { key: "index", header: "#", width: "3rem", render: (_, { index }) => index + 1 },
    {
      key: "command",
      header: "Command",
      render: (_, { command }) => <a href={commandHref(command)}>{command}</a>,
    },
    {
      key: "actions",
      header: "",
      align: "end",
      nowrap: true,
      render: (_, { command, index }) => (
        <span class="row-actions">
          <Button size="sm" variant="ghost" disabled={index === 0} onClick={() => move(index, -1)}>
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
            onClick={() => setSelected(selected().filter((other) => other !== command))}
          >
            Remove
          </Button>
        </span>
      ),
    },
  ];

  return (
    <PageForm
      submitLabel={props.submitLabel}
      actions={props.actions}
      isDisabled={name().trim() === "" || events().length === 0 || selected().length === 0}
      onSubmit={() =>
        props.onSave({
          name: name().trim(),
          events: events(),
          branches: parseLines(branches()),
          paths: parseLines(paths()),
          commands: selected(),
        })
      }
    >
      <TextField
        label="Name"
        hint="Letters, digits, _, . and -, starting with a letter or a digit"
        value={name()}
        onInput={setName}
      />
      <fieldset class="checkbox-group">
        <legend>Events</legend>
        <For each={TRIGGER_EVENTS}>
          {(event) => (
            <Checkbox
              label={event}
              hint={EVENT_HINTS[event]}
              checked={events().includes(event)}
              onChange={(isOn) => toggleEvent(event, isOn)}
            />
          )}
        </For>
      </fieldset>
      <TextArea
        label="Branches"
        hint="Patterns of the base branch of the proposal, one a line; empty for all"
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
        <Table
          aria-label="Commands, in order"
          columns={orderColumns}
          data={selected().map((command, index) => ({ command, index }))}
        />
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
    </PageForm>
  );
}
