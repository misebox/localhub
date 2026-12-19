import { Show } from "solid-js";
import type { ItemMark, ItemState } from "../api/types.ts";

/** A state as a glyph and a color, so it reads without the color too. */
export function StateLabel(props: { state: string }) {
  return (
    <span class={["label", `s-${props.state.replaceAll("_", "-")}`]}>
      {props.state.replaceAll("_", " ")}
    </span>
  );
}

/** The state of an item, and its mark beside it: open and draft, closed and merged. */
export function ItemStateLabel(props: { state: ItemState; mark: ItemMark | null }) {
  return (
    <span class="item-state">
      <StateLabel state={props.state} />
      <Show when={props.mark}>{(mark) => <StateLabel state={mark()} />}</Show>
    </span>
  );
}
