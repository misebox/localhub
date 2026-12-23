import { useNavigate } from "@solidjs/router";
import { createSignal, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Issue, IssueType, ItemRef, LabelList } from "../api/types.ts";
import { PageForm } from "../components/PageForm.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { sameName } from "../item/findLabels.ts";
import { ISSUE_TYPE_HINTS, ISSUE_TYPE_OPTIONS, parseIssueType } from "../item/issueTypes.ts";
import { LabelEditor } from "../item/LabelEditor.tsx";
import { IssueLinks } from "../item/LinkedIssues.tsx";
import { Section } from "../item/SideParts.tsx";
import { itemHref } from "../paths.ts";
import { SelectInput, TextArea, TextField } from "../ui";

export function NewIssuePage() {
  const navigate = useNavigate();
  const [title, setTitle] = createSignal("");
  const [body, setBody] = createSignal("");
  const [issueType, setIssueType] = createSignal<IssueType | null>(null);
  const [dependsOn, setDependsOn] = createSignal<readonly ItemRef[]>([]);
  const [related, setRelated] = createSignal<readonly ItemRef[]>([]);
  const [labelNames, setLabelNames] = createSignal<readonly string[]>([]);
  const labels = createRemote<LabelList>(() => "/api/labels");

  async function create(): Promise<void> {
    const { id } = await sendJson<Issue>("POST", "/api/issues", {
      title: title(),
      body: body(),
      issueType: issueType(),
      labels: labelNames(),
      dependsOn: dependsOn().map((issue) => issue.id),
      related: related().map((issue) => issue.id),
    });
    navigate(itemHref("issue", id));
  }

  return (
    <>
      <PageTitle text="New issue" />
      <PageForm
        submitLabel="Create issue"
        isDisabled={title().trim() === ""}
        onSubmit={create}
        side={
          <>
            <Section title="Type" isShown>
              <SelectInput
                aria-label="Type"
                size="sm"
                value={issueType() ?? ""}
                options={ISSUE_TYPE_OPTIONS}
                onChange={(value) => setIssueType(parseIssueType(value))}
              />
              <Show when={issueType()}>
                {(type) => <p class="muted">{ISSUE_TYPE_HINTS[type()]}</p>}
              </Show>
            </Section>
            <Loading fallback={<p class="muted">Loading labels</p>}>
              <LabelEditor
                labels={labelNames().map(
                  (name) => labels().labels.find((label) => sameName(label.name, name)) ?? { name },
                )}
                onAdd={(name) => setLabelNames([...labelNames(), name])}
                onRemove={(name) =>
                  setLabelNames(labelNames().filter((other) => !sameName(other, name)))
                }
              />
            </Loading>
            <IssueLinks
              title="Depends on"
              issues={dependsOn()}
              opensTab
              onAdd={(issue) => setDependsOn([...dependsOn(), issue])}
              onRemove={({ id }) => setDependsOn(dependsOn().filter((issue) => issue.id !== id))}
            />
            <IssueLinks
              title="Related issues"
              issues={related()}
              opensTab
              onAdd={(issue) => setRelated([...related(), issue])}
              onRemove={({ id }) => setRelated(related().filter((issue) => issue.id !== id))}
            />
          </>
        }
      >
        <TextField label="Title" value={title()} onInput={setTitle} autofocus />
        <TextArea label="Description (Markdown)" rows={14} value={body()} onInput={setBody} />
      </PageForm>
    </>
  );
}
