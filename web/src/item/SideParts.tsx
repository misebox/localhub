import type { JSX } from "@solidjs/web";
import { For, Show } from "solid-js";
import type { ItemKind, ItemRef } from "../api/types.ts";
import { ItemStateLabel } from "../components/StateLabel.tsx";
import { itemHref } from "../paths.ts";

interface SectionProps {
  title: string;
  isShown: boolean;
  /** A button at the right of the title. */
  action?: JSX.Element;
  children: JSX.Element;
}

export function Section(props: SectionProps) {
  return (
    <Show when={props.isShown}>
      <section>
        <header>
          <h2>{props.title}</h2>
          {props.action}
        </header>
        {props.children}
      </section>
    </Show>
  );
}

interface ItemRefsProps {
  kind: ItemKind;
  items: readonly ItemRef[];
  /** Keeps what is typed in the page. */
  opensTab?: boolean;
  /** A button after the state of an item. */
  action?: (item: ItemRef) => JSX.Element;
}

export function ItemRefs(props: ItemRefsProps) {
  return (
    <ul>
      <For each={props.items}>
        {(item) => (
          <li>
            <a href={itemHref(props.kind, item.id)} target={props.opensTab ? "_blank" : undefined}>
              #{item.id} {item.title}
            </a>
            <div class="item-ref-bar">
              <ItemStateLabel state={item.state} mark={item.mark} />
              {props.action?.(item)}
            </div>
          </li>
        )}
      </For>
    </ul>
  );
}
