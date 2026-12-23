import { useNavigate } from "@solidjs/router";
import { createMemo, createSignal, Loading, untrack } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, ItemRef, Proposal, TextSetting } from "../api/types.ts";
import { PageForm } from "../components/PageForm.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { IssueLinks } from "../item/LinkedIssues.tsx";
import { itemHref } from "../paths.ts";
import { Checkbox, Select, Skeleton, TextArea, TextField } from "../ui";

export function NewProposalPage() {
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  const template = createRemote<TextSetting>(() => "/api/templates/proposal");
  return (
    <>
      <PageTitle text="New proposal" />
      <Loading fallback={<Skeleton height="16rem" />}>
        <ProposalForm branches={list().branches} template={template().body} />
      </Loading>
    </>
  );
}

function ProposalForm(props: { branches: readonly Branch[]; template: string }) {
  const navigate = useNavigate();
  const candidates = () =>
    props.branches.filter(({ name, baseBranch, proposal }) => name !== baseBranch && !proposal);
  // Stays when another branch gets a newer commit.
  const [branchName, setBranchName] = createSignal(untrack(() => candidates()[0]?.name ?? ""));
  const branch = createMemo(() => props.branches.find(({ name }) => name === branchName()));
  const defaultBase = createMemo(() => branch()?.baseBranch ?? props.branches[0]?.baseBranch ?? "");
  const ownIssue = createMemo(() => branch()?.issue ?? null, {
    equals: (a, b) => a?.id === b?.id,
  });

  const [baseBranch, setBaseBranch] = createSignal(() => defaultBase());
  const [issues, setIssues] = createSignal<readonly ItemRef[]>(() => {
    const issue = ownIssue();
    return issue ? [issue] : [];
  });
  const [title, setTitle] = createSignal("");
  // Starts from the template; a later change of the template keeps what is written.
  const [body, setBody] = createSignal(untrack(() => props.template));
  const [isDraft, setIsDraft] = createSignal(false);

  const hasBranch = () => branchName() !== "";
  const defaultTitle = () =>
    issues()[0]?.title ?? (hasBranch() ? "Subject of the first commit" : "");

  async function create(): Promise<void> {
    const { id } = await sendJson<Proposal>("POST", "/api/proposals", {
      title: title().trim() === "" ? null : title(),
      body: body(),
      branch: hasBranch() ? branchName() : null,
      baseBranch: baseBranch(),
      issues: issues().map((issue) => issue.id),
      isDraft: isDraft() || !hasBranch(),
    });
    navigate(itemHref("proposal", id));
  }

  return (
    <PageForm
      submitLabel="Create proposal"
      isDisabled={title().trim() === "" && defaultTitle() === ""}
      onSubmit={create}
      side={
        <IssueLinks
          title="Issues"
          issues={issues()}
          opensTab
          onAdd={(issue) => setIssues([...issues(), issue])}
          onRemove={({ id }) => setIssues(issues().filter((issue) => issue.id !== id))}
        />
      }
    >
      <div class="field-row">
        <Select
          label="Branch"
          value={branchName()}
          options={[
            ...candidates().map(({ name }) => ({ value: name, label: name })),
            { value: "", label: "None yet (draft)" },
          ]}
          onChange={setBranchName}
        />
        <Select
          label="Merge into"
          value={baseBranch()}
          options={props.branches
            .filter(({ name }) => name !== branchName())
            .map(({ name }) => ({ value: name, label: name }))}
          onChange={setBaseBranch}
        />
      </div>
      <TextField
        label="Title"
        placeholder={defaultTitle()}
        value={title()}
        onInput={setTitle}
        autofocus
      />
      <TextArea label="Description (Markdown)" rows={14} value={body()} onInput={setBody} />
      <Checkbox
        label="Draft"
        checked={isDraft() || !hasBranch()}
        disabled={!hasBranch()}
        onChange={setIsDraft}
      />
    </PageForm>
  );
}
