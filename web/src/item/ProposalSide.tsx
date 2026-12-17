import { Show } from "solid-js";
import type { Proposal } from "../api/types.ts";
import { BranchLink } from "../components/BranchLink.tsx";
import { LinkedIssues } from "./LinkedIssues.tsx";
import { Section } from "./SideParts.tsx";

export function ProposalSide(props: { proposal: Proposal }) {
  return (
    <aside class="side">
      <Section title="Branch" isShown={props.proposal.branch !== null}>
        <Show when={props.proposal.branch}>{(branch) => <BranchLink branch={branch()} />}</Show>
      </Section>
      <Section title="Merges into" isShown>
        <BranchLink branch={props.proposal.baseBranch} />
      </Section>
      <LinkedIssues title="Issues" issues={props.proposal.issues} path="issues" />
    </aside>
  );
}
