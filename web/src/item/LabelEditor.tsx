import { createSignal, For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Label, LabelList } from "../api/types.ts";
import { LabelChip } from "../components/LabelChip.tsx";
import { Button, SearchField } from "../ui";
import { findLabels } from "./findLabels.ts";
import { Section } from "./SideParts.tsx";

interface LabelEditorProps {
  /** A label without a color is made when the form is sent. */
  labels: readonly (Label | { name: string; color?: undefined })[];
  isBusy?: boolean;
  isReadOnly?: boolean;
  onAdd: (name: string) => void;
  onRemove: (name: string) => void;
}

/** The labels of an issue, with a button to add and remove some. */
export function LabelEditor(props: LabelEditorProps) {
  const [isEditing, setIsEditing] = createSignal(false);
  return (
    <Section
      title="Labels"
      isShown={props.labels.length > 0 || !props.isReadOnly}
      action={
        <Show when={!props.isReadOnly}>
          <Button
            size="sm"
            variant="ghost"
            aria-label={`${isEditing() ? "Finish editing" : "Edit"} labels`}
            onClick={() => setIsEditing(!isEditing())}
          >
            {isEditing() ? "Done" : "Edit"}
          </Button>
        </Show>
      }
    >
      <Show when={props.labels.length > 0} fallback={<p class="muted">None</p>}>
        <span class="label-chips">
          <For each={props.labels}>
            {(label) => (
              <LabelChip
                name={label.name}
                color={label.color}
                isLink={!isEditing() && label.color !== undefined}
                action={
                  <Show when={isEditing()}>
                    <button
                      type="button"
                      aria-label={`Remove the label ${label.name}`}
                      disabled={props.isBusy}
                      onClick={() => props.onRemove(label.name)}
                    >
                      ×
                    </button>
                  </Show>
                }
              />
            )}
          </For>
        </span>
      </Show>
      <Show when={isEditing()}>
        <Loading fallback={<p class="muted">Loading labels</p>}>
          <LabelPicker
            excluded={props.labels.map((label) => label.name)}
            isBusy={props.isBusy ?? false}
            onPick={props.onAdd}
          />
        </Loading>
      </Show>
    </Section>
  );
}

interface LabelPickerProps {
  excluded: readonly string[];
  isBusy: boolean;
  onPick: (name: string) => void;
}

/** Finds a label by its name, or makes one of what is typed. */
function LabelPicker(props: LabelPickerProps) {
  const list = createRemote<LabelList>(() => "/api/labels");
  const [query, setQuery] = createSignal("");
  const found = () => findLabels(list().labels, query(), props.excluded, list().maxName);
  const pick = (name: string) => {
    props.onPick(name);
    setQuery("");
  };
  const isFull = () => list().labels.length >= list().maxCount;
  return (
    <div class="issue-picker">
      <SearchField
        size="sm"
        aria-label="Find a label to add"
        placeholder="Add or make a label"
        value={query()}
        onInput={setQuery}
        onSearch={() => {
          const exact = found().labels.find(
            (label) => label.name.toLowerCase() === query().trim().toLowerCase(),
          );
          const name = exact?.name ?? found().newName;
          if (name !== null && name !== undefined) pick(name);
        }}
      />
      <ul>
        <For each={found().labels} keyed={(label: Label) => label.name}>
          {(label) => (
            <li>
              <button type="button" disabled={props.isBusy} onClick={() => pick(label().name)}>
                <LabelChip name={label().name} color={label().color} />
              </button>
            </li>
          )}
        </For>
        <Show when={found().newName}>
          {(name) => (
            <li>
              <button
                type="button"
                disabled={props.isBusy || isFull()}
                onClick={() => pick(name())}
              >
                Make the label “{name()}”
              </button>
            </li>
          )}
        </Show>
      </ul>
      <Show when={isFull() && found().newName !== null}>
        <p class="muted">The project has {list().maxCount} labels, the most it can have</p>
      </Show>
      <Show when={found().labels.length === 0 && found().newName === null}>
        <p class="muted">No label found</p>
      </Show>
    </div>
  );
}
