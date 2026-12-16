import type { JSX } from "@solidjs/web";
import { For, Show } from "solid-js";
import type { Issue, ItemRef } from "../api/types.ts";
import { BranchLink } from "../components/BranchLink.tsx";
import { StateLabel } from "../components/StateLabel.tsx";

export function IssueSide(props: { issue: Issue }) {
  return (
    <aside class="side">
      <Section title="Proposals" isShown={props.issue.proposals.length > 0}>
        <ItemRefs items={props.issue.proposals} />
      </Section>
      <Section title="Branches" isShown={props.issue.branches.length > 0}>
        <For each={props.issue.branches}>{(branch) => <BranchLink branch={branch.name} />}</For>
      </Section>
      <Section title="Depends on" isShown={props.issue.dependsOn.length > 0}>
        <ItemRefs items={props.issue.dependsOn} />
      </Section>
      <Section title="Needed by" isShown={props.issue.dependents.length > 0}>
        <ItemRefs items={props.issue.dependents} />
      </Section>
    </aside>
  );
}

function Section(props: { title: string; isShown: boolean; children: JSX.Element }) {
  return (
    <Show when={props.isShown}>
      <section>
        <h2>{props.title}</h2>
        {props.children}
      </section>
    </Show>
  );
}

function ItemRefs(props: { items: readonly ItemRef[] }) {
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
