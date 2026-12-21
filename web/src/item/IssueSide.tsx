import { For } from "solid-js";
import type { Issue } from "../api/types.ts";
import { BranchLink } from "../components/BranchLink.tsx";
import { IssueTypeSection } from "./IssueTypeSection.tsx";
import { LabelsSection } from "./LabelsSection.tsx";
import { LinkedIssues } from "./LinkedIssues.tsx";
import { ItemRefs, Section } from "./SideParts.tsx";

/** The sections of the side column of an issue. */
export function IssueSide(props: { issue: Issue }) {
  return (
    <>
      <IssueTypeSection issueType={props.issue.issueType} />
      <LabelsSection labels={props.issue.labels} />
      <Section title="Proposals" isShown={props.issue.proposals.length > 0}>
        <ItemRefs items={props.issue.proposals} />
      </Section>
      <Section title="Branches" isShown={props.issue.branches.length > 0}>
        <For each={props.issue.branches}>{(branch) => <BranchLink branch={branch.name} />}</For>
      </Section>
      <LinkedIssues title="Depends on" issues={props.issue.dependsOn} path="dependencies" />
      <Section title="Needed by" isShown={props.issue.dependents.length > 0}>
        <ItemRefs items={props.issue.dependents} />
      </Section>
      <LinkedIssues title="Related" issues={props.issue.related} path="related" />
    </>
  );
}
