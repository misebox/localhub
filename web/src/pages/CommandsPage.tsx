import { useNavigate, useParams } from "@solidjs/router";
import type { JSX } from "@solidjs/web";
import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Command, CommandFields, Run } from "../api/types.ts";
import { to } from "../project.ts";
import {
  commandHref,
  describeOrigin,
  formatEnv,
  parseEnv,
  parseLines,
  runHref,
} from "../commands/runs.ts";
import { Age } from "../components/Age.tsx";
import { CommitLink } from "../components/CommitLink.tsx";
import { PageForm } from "../components/PageForm.tsx";
import { ProjectHeader } from "../components/ProjectHeader.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import {
  Button,
  Checkbox,
  EmptyState,
  Skeleton,
  Table,
  TextArea,
  TextField,
  type Column,
} from "../ui";

const COLUMNS: Column<Command>[] = [
  {
    key: "name",
    header: "Name",
    nowrap: true,
    render: (_, { name }) => <a href={commandHref(name)}>{name}</a>,
  },
  {
    key: "description",
    header: "Description",
    render: (_, { description }) => (
      <Show when={description} fallback={<span class="muted">none</span>}>
        {description}
      </Show>
    ),
  },
  { key: "line", header: "Command", render: (_, { line }) => <code>{line}</code> },
  {
    key: "triggers",
    header: "Runs on",
    render: (_, command) => <RunsOn command={command} />,
  },
  {
    key: "lastRun",
    header: "Last run",
    nowrap: true,
    render: (_, { lastRun }) => (
      <Show when={lastRun} fallback={<span class="muted">never</span>}>
        {(run) => (
          <a href={runHref(run().id)}>
            <StateLabel state={run().state} />
          </a>
        )}
      </Show>
    ),
  },
];

export function CommandsPage() {
  const list = createRemote<{ commands: Command[]; maxCount: number }>(() => "/api/commands");
  return (
    <>
      <ProjectHeader tab="Commands" />
      <p class="muted">
        Commands run with <code>sh -c</code> in a worktree of lh: from the Branches page, the
        shortcut buttons of the overview, and the triggers. <code>lh run &lt;name&gt;</code> runs
        one in the current worktree.
      </p>
      <Loading fallback={<Skeleton height="16rem" />}>
        <Show
          when={list().commands.length < list().maxCount}
          fallback={<p class="muted">A project can have {list().maxCount} commands at most.</p>}
        >
          <p>
            <a
              class="so-button so-button--primary so-button--md"
              href={to("/project/commands/new")}
            >
              Add command
            </a>
          </p>
        </Show>
        <Show when={list().commands.length > 0} fallback={<EmptyState title="No commands yet" />}>
          <Table aria-label="Commands" columns={COLUMNS} data={list().commands} />
        </Show>
      </Loading>
    </>
  );
}

export function NewCommandPage() {
  const navigate = useNavigate();
  return (
    <>
      <ProjectHeader tab="Commands" />
      <h2>Add a command</h2>
      <CommandForm
        submitLabel="Add command"
        actions={
          <a class="so-button so-button--ghost so-button--md" href={to("/project/commands")}>
            Cancel
          </a>
        }
        onSave={async (fields) => {
          const command = await sendJson<Command>("POST", "/api/commands", fields);
          navigate(commandHref(command.name));
        }}
      />
    </>
  );
}

type CommandWithRuns = { command: Command; runs: Run[] };

function readCommand(name: () => string) {
  return createRemote<CommandWithRuns>(() => apiPathOf(name()));
}

function apiPathOf(name: string): string {
  return `/api/commands/${encodeURIComponent(name)}`;
}

export function CommandPage() {
  const params = useParams<{ name: string }>();
  const found = readCommand(() => params.name);
  const [isDeleting, setIsDeleting] = createSignal(false);
  return (
    <>
      <ProjectHeader tab="Commands" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <div class="title-bar">
          <h2>{found().command.name}</h2>
          <span class="row-actions">
            <a
              class="so-button so-button--neutral so-button--md"
              href={`${commandHref(found().command.name)}/edit`}
            >
              Edit
            </a>
            <Button variant="danger" onClick={() => setIsDeleting(true)}>
              Delete
            </Button>
          </span>
        </div>
        <CommandView command={found().command} />
        <h2>Runs</h2>
        <Show when={found().runs.length > 0} fallback={<p class="muted">It has not run yet.</p>}>
          <Table aria-label="Runs" columns={RUN_COLUMNS} data={found().runs} />
        </Show>
        <DeleteCommandDialog
          name={found().command.name}
          open={isDeleting()}
          onClose={() => setIsDeleting(false)}
        />
      </Loading>
    </>
  );
}

export function EditCommandPage() {
  const params = useParams<{ name: string }>();
  const navigate = useNavigate();
  const found = readCommand(() => params.name);
  const [isDeleting, setIsDeleting] = createSignal(false);
  return (
    <>
      <ProjectHeader tab="Commands" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <h2>Edit {found().command.name}</h2>
        <CommandForm
          command={found().command}
          submitLabel="Save command"
          actions={
            <>
              <a
                class="so-button so-button--ghost so-button--md"
                href={commandHref(found().command.name)}
              >
                Cancel
              </a>
              <Button class="is-end" variant="danger" onClick={() => setIsDeleting(true)}>
                Delete command
              </Button>
            </>
          }
          onSave={async (fields) => {
            const path = apiPathOf(found().command.name);
            const command = await sendJson<Command>("PATCH", path, fields);
            navigate(commandHref(command.name));
          }}
        />
        <DeleteCommandDialog
          name={found().command.name}
          open={isDeleting()}
          onClose={() => setIsDeleting(false)}
        />
      </Loading>
    </>
  );
}

function DeleteCommandDialog(props: { name: string; open: boolean; onClose: () => void }) {
  const navigate = useNavigate();
  return (
    <ConfirmDialog
      open={props.open}
      title={`Delete ${props.name}?`}
      confirmLabel="Delete command"
      variant="danger"
      onConfirm={async () => {
        await sendJson("DELETE", apiPathOf(props.name));
        navigate(to("/project/commands"));
      }}
      onClose={() => props.onClose()}
    >
      <p>Its runs and their logs go too.</p>
    </ConfirmDialog>
  );
}

function CommandView(props: { command: Command }) {
  return (
    <dl class="field-list">
      <dt>Description</dt>
      <dd>
        <Show when={props.command.description} fallback={<None />}>
          {props.command.description}
        </Show>
      </dd>
      <dt>Command</dt>
      <dd>
        <code>{props.command.line}</code>
      </dd>
      <dt>Directory</dt>
      <dd>
        <Show when={props.command.dir} fallback={<span class="muted">the root</span>}>
          {(dir) => <code>{dir()}</code>}
        </Show>
      </dd>
      <dt>Env files</dt>
      <dd>
        <Show when={props.command.envFiles.length > 0} fallback={<None />}>
          <code class="pattern">{props.command.envFiles.join("\n")}</code>
        </Show>
      </dd>
      <dt>Environment variables</dt>
      <dd>
        <Show when={props.command.env.length > 0} fallback={<None />}>
          <code class="pattern">{formatEnv(props.command.env)}</code>
        </Show>
      </dd>
      <dt>Runs on</dt>
      <dd>
        <Show
          when={props.command.isShortcut || props.command.triggers.length > 0}
          fallback={<span class="muted">only when started by hand</span>}
        >
          <RunsOn command={props.command} />
        </Show>
      </dd>
    </dl>
  );
}

function None() {
  return <span class="muted">none</span>;
}

function RunsOn(props: { command: Command }) {
  return (
    <span class="row-actions">
      <Show when={props.command.isShortcut}>
        <span class="tag">shortcut</span>
      </Show>
      <For each={props.command.triggers}>
        {(trigger) => (
          <a class="tag" href={to(`/project/triggers/${encodeURIComponent(trigger)}`)}>
            {trigger}
          </a>
        )}
      </For>
    </span>
  );
}

export const RUN_COLUMNS: Column<Run>[] = [
  {
    key: "id",
    header: "Run",
    nowrap: true,
    render: (_, { id }) => <a href={runHref(id)}>{id}</a>,
  },
  {
    key: "state",
    header: "State",
    nowrap: true,
    render: (_, { state }) => <StateLabel state={state} />,
  },
  {
    key: "origin",
    header: "Where",
    render: (_, run) => (
      <span>
        {describeOrigin(run)}{" "}
        <Show when={run.commit}>{(commit) => <CommitLink hash={commit()} />}</Show>
      </span>
    ),
  },
  {
    key: "startedAt",
    header: "Started",
    align: "end",
    nowrap: true,
    render: (_, { startedAt }) => <Age at={startedAt} />,
  },
];

interface CommandFormProps {
  command?: Command;
  submitLabel: string;
  /** Buttons after the submit button. */
  actions?: JSX.Element;
  onSave: (fields: CommandFields) => Promise<void>;
}

function CommandForm(props: CommandFormProps) {
  const [name, setName] = createSignal(() => props.command?.name ?? "");
  const [description, setDescription] = createSignal(() => props.command?.description ?? "");
  const [line, setLine] = createSignal(() => props.command?.line ?? "");
  const [dir, setDir] = createSignal(() => props.command?.dir ?? "");
  const [envFiles, setEnvFiles] = createSignal(() => (props.command?.envFiles ?? []).join("\n"));
  const [env, setEnv] = createSignal(() => formatEnv(props.command?.env ?? []));
  const [isShortcut, setIsShortcut] = createSignal(() => props.command?.isShortcut ?? false);
  const parsedEnv = () => parseEnv(env());
  const isEmpty = () => name().trim() === "" || line().trim() === "";

  return (
    <PageForm
      submitLabel={props.submitLabel}
      isDisabled={isEmpty() || parsedEnv() === null}
      actions={props.actions}
      onSubmit={() =>
        props.onSave({
          name: name().trim(),
          description: description().trim(),
          line: line().trim(),
          dir: dir().trim(),
          envFiles: parseLines(envFiles()),
          env: parsedEnv() ?? [],
          isShortcut: isShortcut(),
        })
      }
    >
      <TextField
        label="Name"
        hint="Letters, digits, _, . and -, starting with a letter or a digit"
        value={name()}
        onInput={setName}
      />
      <TextField
        label="Description"
        hint="What it is for, in a line of up to 200 characters; it can be empty"
        value={description()}
        onInput={setDescription}
      />
      <TextField label="Command" hint="One line of shell" value={line()} onInput={setLine} />
      <TextField
        label="Directory"
        hint="Where it runs, from the root of the worktree; empty for the root"
        value={dir()}
        onInput={setDir}
      />
      <TextArea
        label="Env files"
        hint="One path a line, from the root of the repository, read in order"
        rows={2}
        value={envFiles()}
        onInput={setEnvFiles}
      />
      <TextArea
        label="Environment variables"
        hint="NAME=value, one a line; they win over the env files"
        error={parsedEnv() === null ? "Each line needs NAME=value" : undefined}
        rows={2}
        value={env()}
        onInput={setEnv}
      />
      <Checkbox
        label="A button on the overview page, which runs it on the base branch"
        checked={isShortcut()}
        onChange={setIsShortcut}
      />
    </PageForm>
  );
}
