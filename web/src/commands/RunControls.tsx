import { useNavigate } from "@solidjs/router";
import { createSignal, createUniqueId, For, Show } from "solid-js";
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

/**
 * The buttons of the shortcut commands. They run on `branch`, in the worktree where
 * it is checked out, or else on the base branch.
 */
export function ShortcutButtons(props: { commands: readonly Command[]; branch?: string }) {
  const navigate = useNavigate();
  const task = createTask();
  const shortcuts = () => props.commands.filter((command) => command.isShortcut);
  const run = (command: Command) =>
    task.run(async () => navigate(runHref((await startRun(command.name, props.branch)).id)));
  return (
    <Show when={shortcuts().length > 0}>
      <div class="row-actions shortcuts">
        <span class="muted">
          {props.branch === undefined ? "Run on the base branch:" : "Run on this branch:"}
        </span>
        <Show
          when={shortcuts().length <= MAX_SHORTCUT_BUTTONS}
          fallback={<ShortcutMenu commands={shortcuts()} isBusy={task.isBusy()} onRun={run} />}
        >
          <For each={shortcuts()}>
            {(command) => (
              <Button
                size="sm"
                title={command.line}
                disabled={task.isBusy()}
                onClick={() => run(command)}
              >
                {command.name}
              </Button>
            )}
          </For>
        </Show>
        <ErrorText message={task.error()} />
      </div>
    </Show>
  );
}

/** More shortcuts than this go into a menu, so they do not crowd the title. */
const MAX_SHORTCUT_BUTTONS = 3;

/** One button that opens the shortcut commands as a menu. */
function ShortcutMenu(props: {
  commands: readonly Command[];
  isBusy: boolean;
  onRun: (command: Command) => void;
}) {
  const id = createUniqueId();
  const anchor = `--shortcut-menu-${id}`;
  return (
    <>
      <Button
        size="sm"
        popovertarget={id}
        aria-haspopup="menu"
        loading={props.isBusy}
        style={{ "anchor-name": anchor }}
      >
        Run command ▾
      </Button>
      <ul id={id} class="shortcut-menu" popover role="menu" style={{ "position-anchor": anchor }}>
        <For each={props.commands}>
          {(command) => (
            <li role="none">
              <button
                type="button"
                role="menuitem"
                onClick={(event) => {
                  event.currentTarget.closest<HTMLElement>("[popover]")?.hidePopover();
                  props.onRun(command);
                }}
              >
                <span>{command.name}</span>
                <code class="muted">{command.line}</code>
              </button>
            </li>
          )}
        </For>
      </ul>
    </>
  );
}
