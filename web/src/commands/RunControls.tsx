import { useNavigate } from "@solidjs/router";
import { createSignal, For, Show } from "solid-js";
import type { Command } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { createTask } from "../item/createTask.ts";
import { Button, SelectInput } from "../ui";
import { runHref, startRun } from "./runs.ts";

/** Picks a command and runs it on a branch, then opens the run. */
export function RunOnBranch(props: { branch: string; commands: readonly Command[] }) {
  const navigate = useNavigate();
  const task = createTask();
  const [name, setName] = createSignal("");
  const run = () =>
    task.run(async () => navigate(runHref((await startRun(name(), props.branch)).id)));
  return (
    <Show when={props.commands.length > 0}>
      <span class="row-actions">
        <SelectInput
          aria-label={`Command to run on ${props.branch}`}
          class="run-select"
          size="sm"
          value={name()}
          placeholder="Command"
          options={props.commands.map((command) => ({ value: command.name, label: command.name }))}
          onChange={setName}
        />
        <Button size="sm" disabled={name() === ""} loading={task.isBusy()} onClick={run}>
          Run
        </Button>
        <ErrorText message={task.error()} />
      </span>
    </Show>
  );
}

/** The buttons of the shortcut commands, which run on the base branch. */
export function ShortcutButtons(props: { commands: readonly Command[] }) {
  const navigate = useNavigate();
  const task = createTask();
  const shortcuts = () => props.commands.filter((command) => command.isShortcut);
  return (
    <Show when={shortcuts().length > 0}>
      <div class="row-actions">
        <span class="muted">Run on the base branch:</span>
        <For each={shortcuts()}>
          {(command) => (
            <Button
              size="sm"
              title={command.line}
              disabled={task.isBusy()}
              onClick={() =>
                task.run(async () => navigate(runHref((await startRun(command.name)).id)))
              }
            >
              {command.name}
            </Button>
          )}
        </For>
        <ErrorText message={task.error()} />
      </div>
    </Show>
  );
}
