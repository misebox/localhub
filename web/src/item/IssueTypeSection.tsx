import { Show } from "solid-js";
import type { IssueType } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { SelectInput } from "../ui";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { ISSUE_TYPE_HINTS, ISSUE_TYPE_OPTIONS, parseIssueType } from "./issueTypes.ts";
import { Section } from "./SideParts.tsx";

/** The type of the issue. A choice is saved at once; anyone may change it. */
export function IssueTypeSection(props: { issueType: IssueType | null }) {
  const session = useItem();
  const change = createTask();
  const choose = (value: string) =>
    void change.run(() => session.send("PUT", "/type", { issueType: parseIssueType(value) }));
  return (
    <Section title="Type" isShown={props.issueType !== null || !session.item.isDeleted}>
      <SelectInput
        aria-label="Type"
        size="sm"
        value={props.issueType ?? ""}
        options={ISSUE_TYPE_OPTIONS}
        disabled={session.item.isDeleted || change.isBusy()}
        onChange={choose}
      />
      <Show when={props.issueType}>
        {(type) => <p class="muted">{ISSUE_TYPE_HINTS[type()]}</p>}
      </Show>
      <ErrorText message={change.error()} />
    </Section>
  );
}
