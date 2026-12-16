import { For } from "solid-js";
import type { Issue } from "../api/types.ts";
import { BranchLink } from "../components/BranchLink.tsx";
import { ItemRefs, Section } from "./SideParts.tsx";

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
