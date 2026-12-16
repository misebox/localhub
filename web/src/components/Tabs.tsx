import { For } from "solid-js";

interface TabsProps {
  label: string;
  tabs: readonly { label: string; href: string; isCurrent: boolean }[];
}

/** Links between the pages of one thing. */
export function Tabs(props: TabsProps) {
  return (
    <nav class="tabs" aria-label={props.label}>
      <For each={props.tabs} keyed={(tab) => tab.label}>
        {(tab) => (
          <a href={tab().href} class={{ "is-current": tab().isCurrent }}>
            {tab().label}
          </a>
        )}
      </For>
    </nav>
  );
}
