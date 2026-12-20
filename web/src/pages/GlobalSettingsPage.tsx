import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { GlobalSettings, ProjectSummary, Registration } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { PageForm } from "../components/PageForm.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { isTimeZone } from "../format.ts";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { createTask } from "../item/createTask.ts";
import { projectPath } from "../project.ts";
import { Button, Checkbox, Skeleton, TextField, TextFieldInput } from "../ui";

/** The settings of lh for all projects, and the registered projects. */
export function GlobalSettingsPage() {
  const settings = createRemote<GlobalSettings>(() => "/api/global-settings");
  const list = createRemote<{ projects: ProjectSummary[] }>(() => "/api/projects");
  return (
    <>
      <PageTitle text="Global Settings" />
      <Loading fallback={<Skeleton height="10rem" />}>
        <p class="muted">Saved in {settings().path}</p>
        <SettingsForm settings={settings()} />
      </Loading>
      <h2>Projects</h2>
      <p class="muted">lh init and lh update register a project; lh uninstall takes it out.</p>
      <Loading fallback={<Skeleton height="10rem" />}>
        <ul class="registered-projects">
          <For
            each={list().projects.toSorted((a, b) => a.name.localeCompare(b.name))}
            keyed={(project) => project.path}
          >
            {(project) => <ProjectRow project={project()} />}
          </For>
        </ul>
      </Loading>
    </>
  );
}

function SettingsForm(props: { settings: GlobalSettings }) {
  const [port, setPort] = createSignal(() => String(props.settings.port));
  const [strictPort, setStrictPort] = createSignal(() => props.settings.strictPort);
  const [zone, setZone] = createSignal(() => props.settings.timeZone);
  const [maxRuns, setMaxRuns] = createSignal(() =>
    props.settings.maxRuns > 0 ? String(props.settings.maxRuns) : "",
  );
  const maxRunsNumber = () => (maxRuns().trim() === "" ? 0 : Number(maxRuns()));
  const isMaxRunsValid = () =>
    Number.isInteger(maxRunsNumber()) && maxRunsNumber() >= 0 && maxRunsNumber() <= 256;
  const [isSaved, setIsSaved] = createSignal(false);
  const portNumber = () => Number(port());
  const isPortValid = () =>
    Number.isInteger(portNumber()) && portNumber() >= 1 && portNumber() <= 65535;
  const isZoneValid = () => zone().trim() === "" || isTimeZone(zone().trim());

  async function save(): Promise<void> {
    await sendJson<GlobalSettings>("PATCH", "/api/global-settings", {
      port: portNumber(),
      strictPort: strictPort(),
      timeZone: zone().trim(),
      maxRuns: maxRunsNumber(),
    });
    setIsSaved(true);
  }

  return (
    <PageForm
      submitLabel="Save settings"
      isDisabled={!isPortValid() || !isZoneValid() || !isMaxRunsValid()}
      onSubmit={save}
    >
      <TextField
        label="Port"
        hint="The next lh serve listens on it."
        inputmode="numeric"
        value={port()}
        onInput={(value) => {
          setPort(value);
          setIsSaved(false);
        }}
      />
      <Checkbox
        label="Stop when the port is taken, instead of using another one"
        checked={strictPort()}
        onChange={(value) => {
          setStrictPort(value);
          setIsSaved(false);
        }}
      />
      <TextField
        label="Time zone"
        hint="Times on the pages are shown in it, such as Asia/Tokyo. Empty is the browser's."
        error={isZoneValid() ? undefined : `The browser does not know ${zone().trim()}.`}
        placeholder={Intl.DateTimeFormat().resolvedOptions().timeZone}
        value={zone()}
        onInput={(value) => {
          setZone(value);
          setIsSaved(false);
        }}
      />
      <TextField
        label="Commands at once"
        hint={`How many commands run at the same time across all projects; the others wait. Empty is half the CPU cores: ${props.settings.defaultMaxRuns}.`}
        error={isMaxRunsValid() ? undefined : "A whole number from 1 to 256, or empty"}
        inputmode="numeric"
        placeholder={String(props.settings.defaultMaxRuns)}
        value={maxRuns()}
        onInput={(value) => {
          setMaxRuns(value);
          setIsSaved(false);
        }}
      />
      <Show when={isSaved()}>
        <p class="muted" role="status">
          Saved
        </p>
      </Show>
    </PageForm>
  );
}

function ProjectRow(props: { project: ProjectSummary }) {
  const [name, setName] = createSignal(() => props.project.name);
  const task = createTask();
  const change = (body: Partial<Registration>) =>
    void task.run(() =>
      sendJson<Registration>("PATCH", `/api/projects/${props.project.urlName}/registration`, body),
    );
  const isRenamed = () => name().trim() !== "" && name() !== props.project.name;
  const [isRemoving, setIsRemoving] = createSignal(false);

  async function remove(): Promise<void> {
    await sendJson("DELETE", `/api/projects/${props.project.urlName}/registration`);
  }

  return (
    <li>
      <form
        class="registered-project"
        onSubmit={(event) => {
          event.preventDefault();
          if (isRenamed()) change({ name: name() });
        }}
      >
        <TextFieldInput aria-label="Name" value={name()} onInput={setName} />
        <Button size="sm" type="submit" disabled={!isRenamed() || task.isBusy()}>
          Rename
        </Button>
        <Checkbox
          label="Visible"
          checked={props.project.isVisible}
          disabled={task.isBusy()}
          onChange={(isVisible) => change({ isVisible })}
        />
        <a href={projectPath(props.project.urlName)} class="muted path">
          {props.project.path}
        </a>
        <Show when={props.project.isMissing}>
          <span class="problem">Folder not found</span>
          <Button size="sm" variant="danger" onClick={() => setIsRemoving(true)}>
            Remove
          </Button>
        </Show>
      </form>
      <ErrorText message={task.error()} />
      <ConfirmDialog
        open={isRemoving()}
        title={`Remove ${props.project.name}?`}
        confirmLabel="Remove"
        variant="danger"
        onConfirm={remove}
        onClose={() => setIsRemoving(false)}
      >
        <p>
          lh forgets the project. No files are deleted. If the folder comes back, lh update in it
          registers the project again.
        </p>
      </ConfirmDialog>
    </li>
  );
}
