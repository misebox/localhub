import type { JSX } from "@solidjs/web";
import { For, Show } from "solid-js";
import type { Label, LabelColor } from "../api/types.ts";
import { listHref } from "../lists/listQuery.ts";
import { to } from "../project.ts";

interface LabelChipProps {
  name: string;
  /** Undefined for a label that is made when the form is sent. */
  color?: LabelColor | undefined;
  /** Links to the open issues with it. */
  isLink?: boolean | undefined;
  /** A button after the name. */
  action?: JSX.Element;
}

export function LabelChip(props: LabelChipProps) {
  const className = () => `label-chip${props.color ? ` label-${props.color}` : ""}`;
  return (
    <Show
      when={props.isLink}
      fallback={
        <span class={className()}>
          {props.name}
          {props.action}
        </span>
      }
    >
      <a class={className()} href={to(listHref("issue", { labels: [props.name] }))}>
        {props.name}
      </a>
    </Show>
  );
}

export function LabelChips(props: { labels: readonly Label[]; isLink?: boolean | undefined }) {
  return (
    <Show when={props.labels.length > 0}>
      <span class="label-chips">
        <For each={props.labels}>
          {(label) => <LabelChip name={label.name} color={label.color} isLink={props.isLink} />}
        </For>
      </span>
    </Show>
  );
}
