import { createSignal, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, Repository } from "../api/types.ts";
import { PageForm } from "../components/PageForm.tsx";
import { ProjectHeader } from "../components/ProjectHeader.tsx";
import { Checkbox, Select, Skeleton, TextField } from "../ui";

export function SettingsPage() {
  const repository = createRemote<Repository>(() => "/api/repository");
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  return (
    <>
      <ProjectHeader tab="Settings" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <SettingsForm
          repository={repository()}
          branches={list().branches.map((branch) => branch.name)}
        />
      </Loading>
    </>
  );
}

interface SettingsFormProps {
  repository: Repository;
  branches: readonly string[];
}

function SettingsForm(props: SettingsFormProps) {
  const settings = () => props.repository.settings;
  const [name, setName] = createSignal(() => props.repository.name);
  const [baseBranch, setBaseBranch] = createSignal(() =>
    settings().isBaseBranchSet ? settings().baseBranch : "",
  );
  const [requireResolved, setRequireResolved] = createSignal(() => settings().requireResolved);
  const [deleteBranch, setDeleteBranch] = createSignal(() => settings().deleteBranchOnMerge);
  const [isSaved, setIsSaved] = createSignal(false);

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
      <Show when={isSaved()}>
        <p class="muted" role="status">
          Saved
        </p>
      </Show>
    </PageForm>
  );
}
