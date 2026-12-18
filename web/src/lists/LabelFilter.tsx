import { For, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { LabelList } from "../api/types.ts";
import { LabelChip } from "../components/LabelChip.tsx";
import { sameName } from "../item/findLabels.ts";
import { SelectInput } from "../ui";

interface LabelFilterProps {
  chosen: readonly string[];
  onChange: (labels: string[]) => void;
}

/** The labels an issue must all have to be listed. */
export function LabelFilter(props: LabelFilterProps) {
  const list = createRemote<LabelList>(() => "/api/labels");
  const colorOf = (name: string) =>
    list().labels.find((label) => sameName(label.name, name))?.color;
  const others = () =>
    list().labels.filter((label) => !props.chosen.some((name) => sameName(name, label.name)));
  return (
    <Show when={list().labels.length > 0 || props.chosen.length > 0}>
      <div class="label-filter">
        <For each={props.chosen}>
          {(name) => (
            <LabelChip
              name={name}
              color={colorOf(name)}
              action={
                <button
                  type="button"
                  aria-label={`Stop filtering by ${name}`}
                  onClick={() => props.onChange(props.chosen.filter((other) => other !== name))}
                >
                  ×
                </button>
              }
            />
          )}
        </For>
        <Show when={others().length > 0}>
          <SelectInput
            aria-label="Label"
            value=""
            placeholder={props.chosen.length > 0 ? "And label" : "Any label"}
            options={others().map((label) => ({ value: label.name, label: label.name }))}
            onChange={(name) => props.onChange([...props.chosen, name])}
          />
        </Show>
      </div>
    </Show>
  );
}
