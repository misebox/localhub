import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Command, Triggers } from "../api/types.ts";
import { JobSummary } from "../commands/JobSummary.tsx";
import { commandHref } from "../commands/runs.ts";
import { PageForm } from "../components/PageForm.tsx";
import { ProjectHeader } from "../components/ProjectHeader.tsx";
import { Alert, Button, Checkbox, SelectInput, Skeleton } from "../ui";

export function TriggersPage() {
  const triggers = createRemote<Triggers>(() => "/api/triggers");
  const list = createRemote<{ commands: Command[] }>(() => "/api/commands");
  const names = () => list().commands.map((command) => command.name);
  return (
    <>
      <ProjectHeader tab="Triggers" />
      <Alert variant="warning">
        The triggers run code that an agent may have written, without asking. Keep commands that
        hold production keys or passwords out of them.
      </Alert>
      <Loading fallback={<Skeleton height="16rem" />}>
        <h2>Proposal Check</h2>
        <p class="muted">
          Runs on the newest commit of a proposal: when it is made, when its branch has new commits
          while <code>lh serve</code> runs, and from its page. It stops at the first command that
          fails, and a new commit cancels it.
        </p>
        <TriggerForm
          path="/api/triggers/proposal-check"
          selected={triggers().proposalCheck.commands}
          isRequired={triggers().proposalCheck.isRequired}
          names={names()}
        />
        <h2>After Merge</h2>
        <p class="muted">
          Runs on the merge commit after each merge. When one runs, only the newest merge waits for
          it.
        </p>
        <Show when={triggers().afterMerge.latest}>
          {(job) => <JobSummary title="Last After Merge" job={job()} />}
        </Show>
        <TriggerForm
          path="/api/triggers/after-merge"
          selected={triggers().afterMerge.commands}
          names={names()}
        />
      </Loading>
    </>
  );
}

interface TriggerFormProps {
  path: string;
  selected: readonly string[];
  /** Undefined for a trigger that cannot be required. */
  isRequired?: boolean;
  names: readonly string[];
}

/** The commands of a trigger in order, and whether a merge needs it. */
function TriggerForm(props: TriggerFormProps) {
  const [selected, setSelected] = createSignal(() => [...props.selected]);
  const [isRequired, setIsRequired] = createSignal(() => props.isRequired ?? false);
  const [adding, setAdding] = createSignal("");
  const [isSaved, setIsSaved] = createSignal(false);
  const others = () => props.names.filter((name) => !selected().includes(name));

  const change = (next: string[]) => {
    setSelected(next);
    setIsSaved(false);
  };
  const move = (index: number, by: number) => {
    const next = [...selected()];
    const [name] = next.splice(index, 1);
    if (name !== undefined) next.splice(index + by, 0, name);
    change(next);
  };

  return (
    <PageForm
      submitLabel="Save"
      onSubmit={async () => {
        const body = {
          commands: selected(),
          ...(props.isRequired === undefined ? {} : { isRequired: isRequired() }),
        };
        await sendJson("PUT", props.path, body);
        setIsSaved(true);
      }}
    >
      <Show when={selected().length > 0} fallback={<p class="muted">No commands</p>}>
        <ol>
          <For each={selected()} keyed={false}>
            {(name, index) => (
              <li>
                <span class="row-actions">
                  <a href={commandHref(name())}>{name()}</a>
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
                    onClick={() => change(selected().filter((other) => other !== name()))}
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
            options={others().map((name) => ({ value: name, label: name }))}
            onChange={setAdding}
          />
          <Button
            size="sm"
            disabled={adding() === ""}
            onClick={() => {
              change([...selected(), adding()]);
              setAdding("");
            }}
          >
            Add
          </Button>
        </span>
      </Show>
      <Show when={props.isRequired !== undefined}>
        <Checkbox
          label="A proposal is merged only when its newest commit passed"
          checked={isRequired()}
          onChange={(value) => {
            setIsRequired(value);
            setIsSaved(false);
          }}
        />
      </Show>
      <Show when={isSaved()}>
        <p class="muted" role="status">
          Saved
        </p>
      </Show>
    </PageForm>
  );
}
