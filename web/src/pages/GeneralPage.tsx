import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, Repository, Triggers } from "../api/types.ts";
import { PageForm } from "../components/PageForm.tsx";
import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { Checkbox, Select, Skeleton, TextField } from "../ui";

export function GeneralPage() {
  const repository = createRemote<Repository>(() => "/api/repository");
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  const triggers = createRemote<Triggers>(() => "/api/triggers");
  return (
    <>
      <SettingsHeader tab="General" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <SettingsForm
          repository={repository()}
          branches={list().branches.map((branch) => branch.name)}
          proposalTriggers={triggers()
            .triggers.filter((trigger) => trigger.events.includes("proposal"))
            .map((trigger) => trigger.name)}
        />
      </Loading>
    </>
  );
}

interface SettingsFormProps {
  repository: Repository;
  branches: readonly string[];
  /** The names of the triggers on `proposal`, which a merge may require. */
  proposalTriggers: readonly string[];
}

function SettingsForm(props: SettingsFormProps) {
  const settings = () => props.repository.settings;
  const [name, setName] = createSignal(() => props.repository.name);
  const [baseBranch, setBaseBranch] = createSignal(() =>
    settings().isBaseBranchSet ? settings().baseBranch : "",
  );
  const [requireResolved, setRequireResolved] = createSignal(() => settings().requireResolved);
  const [deleteBranch, setDeleteBranch] = createSignal(() => settings().deleteBranchOnMerge);
  const [required, setRequired] = createSignal(() => [...settings().requiredTriggers]);
  const [isSaved, setIsSaved] = createSignal(false);
  const toggleRequired = (trigger: string, isOn: boolean) =>
    setRequired(
      props.proposalTriggers.filter((other) =>
        other === trigger ? isOn : required().includes(other),
      ),
    );

  /** Takes a change of a field, which is not saved yet. */
  const edit =
    <T,>(set: (value: T) => unknown) =>
    (value: T) => {
      set(value);
      setIsSaved(false);
    };

  async function save(): Promise<void> {
    await sendJson<Repository>("PATCH", "/api/settings", {
      name: name(),
      baseBranch: baseBranch(),
      requireResolved: requireResolved(),
      deleteBranchOnMerge: deleteBranch(),
      requiredTriggers: required(),
    });
    setIsSaved(true);
  }

  return (
    <PageForm submitLabel="Save settings" isDisabled={name().trim() === ""} onSubmit={save}>
      <TextField label="Project name" value={name()} onInput={edit(setName)} />
      <Select
        label="Base branch"
        hint="New branches start from it, and proposals merge into it."
        value={baseBranch()}
        options={[
          { value: "", label: "main or master" },
          ...props.branches.map((branch) => ({ value: branch, label: branch })),
        ]}
        onChange={edit(setBaseBranch)}
      />
      <Checkbox
        label="Unresolved comments stop an approval and a merge"
        checked={requireResolved()}
        onChange={edit(setRequireResolved)}
      />
      <Checkbox
        label="A merge deletes the branch of the proposal"
        checked={deleteBranch()}
        onChange={edit(setDeleteBranch)}
      />
      <fieldset class="checkbox-group">
        <legend>Triggers that must pass on the newest commit before a merge</legend>
        <For
          each={props.proposalTriggers}
          fallback={<p class="muted">No trigger runs on proposal.</p>}
        >
          {(trigger) => (
            <Checkbox
              label={trigger}
              checked={required().includes(trigger)}
              onChange={edit((isOn: boolean) => toggleRequired(trigger, isOn))}
            />
          )}
        </For>
      </fieldset>
      <Show when={isSaved()}>
        <p class="muted" role="status">
          Saved
        </p>
      </Show>
    </PageForm>
  );
}
