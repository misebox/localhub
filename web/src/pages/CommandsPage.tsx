import { useNavigate, useParams } from "@solidjs/router";
import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Command, CommandFields, Run, Trigger } from "../api/types.ts";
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

const TRIGGER_LABELS: Record<Trigger, string> = {
  proposal_check: "Proposal Check",
  after_merge: "After Merge",
};

const COLUMNS: Column<Command>[] = [
  {
    key: "name",
    header: "Name",
    nowrap: true,
    render: (_, { name }) => <a href={commandHref(name)}>{name}</a>,
  },
  { key: "line", header: "Command", render: (_, { line }) => <code>{line}</code> },
  {
    key: "triggers",
    header: "Runs on",
    render: (_, command) => (
      <span class="row-actions">
        <Show when={command.isShortcut}>
          <span class="tag">shortcut</span>
        </Show>
        <For each={command.triggers}>
          {(trigger) => <span class="tag">{TRIGGER_LABELS[trigger]}</span>}
        </For>
      </span>
    ),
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
  const navigate = useNavigate();
  return (
    <>
      <ProjectHeader tab="Commands" />
      <p class="muted">
        Commands run with <code>sh -c</code> in a worktree of lh: from the Branches page, the
        shortcut buttons of the overview, and the triggers. <code>lh run &lt;name&gt;</code> runs
        one in the current worktree.
      </p>
      <Loading fallback={<Skeleton height="16rem" />}>
        <Show when={list().commands.length > 0} fallback={<EmptyState title="No commands yet" />}>
          <Table aria-label="Commands" columns={COLUMNS} data={list().commands} />
        </Show>
        <h2>Add a command</h2>
        <Show
          when={list().commands.length < list().maxCount}
          fallback={<p class="muted">A project can have {list().maxCount} commands at most.</p>}
        >
          <CommandForm
            submitLabel="Add command"
            onSave={async (fields) => {
              const command = await sendJson<Command>("POST", "/api/commands", fields);
              navigate(commandHref(command.name));
            }}
          />
        </Show>
      </Loading>
    </>
  );
}

export function CommandPage() {
  const params = useParams<{ name: string }>();
  const navigate = useNavigate();
  const found = createRemote<{ command: Command; runs: Run[] }>(
    () => `/api/commands/${encodeURIComponent(params.name)}`,
  );
  const [isDeleting, setIsDeleting] = createSignal(false);
  const path = () => `/api/commands/${encodeURIComponent(found().command.name)}`;
  return (
    <>
      <ProjectHeader tab="Commands" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <h2>{found().command.name}</h2>
        <CommandForm
          command={found().command}
          submitLabel="Save command"
          onSave={async (fields) => {
            const command = await sendJson<Command>("PATCH", path(), fields);
            if (command.name !== params.name) navigate(commandHref(command.name));
          }}
        />
        <p>
          <Button variant="danger" onClick={() => setIsDeleting(true)}>
            Delete command
          </Button>
        </p>
        <h2>Runs</h2>
        <Show when={found().runs.length > 0} fallback={<p class="muted">It has not run yet.</p>}>
          <Table aria-label="Runs" columns={RUN_COLUMNS} data={found().runs} />
        </Show>
        <ConfirmDialog
          open={isDeleting()}
          title={`Delete ${found().command.name}?`}
          confirmLabel="Delete command"
          variant="danger"
          onConfirm={async () => {
            await sendJson("DELETE", path());
            navigate(to("/project/commands"));
          }}
          onClose={() => setIsDeleting(false)}
        >
          <p>Its runs and their logs go too.</p>
        </ConfirmDialog>
      </Loading>
    </>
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
  onSave: (fields: CommandFields) => Promise<void>;
}

function CommandForm(props: CommandFormProps) {
  const [name, setName] = createSignal(() => props.command?.name ?? "");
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
      onSubmit={() =>
        props.onSave({
          name: name().trim(),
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
