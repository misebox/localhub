import type { JSX } from "@solidjs/web";
import { For, Show } from "solid-js";
import type { ItemRef } from "../api/types.ts";
import { StateLabel } from "../components/StateLabel.tsx";

export function Section(props: { title: string; isShown: boolean; children: JSX.Element }) {
  return (
    <Show when={props.isShown}>
      <section>
        <h2>{props.title}</h2>
        {props.children}
      </section>
    </Show>
  );
}

export function ItemRefs(props: { items: readonly ItemRef[] }) {
  return (
    <ul>
      <For each={props.items}>
        {(item) => (
          <li>
            <a href={`/${item.id}`}>
              #{item.id} {item.title}
            </a>
            <StateLabel state={item.state} />
          </li>
        )}
      </For>
    </ul>
  );
}
