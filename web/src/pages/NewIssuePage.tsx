import { useNavigate } from "@solidjs/router";
import { createSignal } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { Issue, ItemRef } from "../api/types.ts";
import { PageForm } from "../components/PageForm.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { IssueLinks } from "../item/LinkedIssues.tsx";
import { TextArea, TextField } from "../ui";

export function NewIssuePage() {
  const navigate = useNavigate();
  const [title, setTitle] = createSignal("");
  const [body, setBody] = createSignal("");
  const [dependsOn, setDependsOn] = createSignal<readonly ItemRef[]>([]);
  const [related, setRelated] = createSignal<readonly ItemRef[]>([]);

  async function create(): Promise<void> {
    const { id } = await sendJson<Issue>("POST", "/api/issues", {
      title: title(),
      body: body(),
      dependsOn: dependsOn().map((issue) => issue.id),
      related: related().map((issue) => issue.id),
    });
    navigate(`/${id}`);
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
