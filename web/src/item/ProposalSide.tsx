import { Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { Proposal } from "../api/types.ts";
import { JobSummary } from "../commands/JobSummary.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button } from "../ui";
import { createTask } from "./createTask.ts";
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
      <CheckSection proposal={props.proposal} />
      <Section title="After Merge" isShown={props.proposal.afterMerge !== null}>
        <Show when={props.proposal.afterMerge}>{(job) => <JobSummary job={job()} />}</Show>
      </Section>
    </aside>
  );
}

/** The newest Proposal Check, and a button that runs it again. */
function CheckSection(props: { proposal: Proposal }) {
  const task = createTask();
  const isActive = () => props.proposal.state === "open" || props.proposal.state === "draft";
  return (
    <Section
      title={props.proposal.isCheckRequired ? "Proposal Check (required)" : "Proposal Check"}
      isShown={props.proposal.check !== null || (isActive() && props.proposal.branch !== null)}
      action={
        <Show when={isActive() && props.proposal.branch !== null}>
          <Button
            size="sm"
            variant="ghost"
            loading={task.isBusy()}
            onClick={() =>
              task.run(() => sendJson("POST", `/api/proposals/${props.proposal.id}/check`))
            }
          >
            Run
          </Button>
        </Show>
      }
    >
      <Show when={props.proposal.check} fallback={<p class="muted">It has not run.</p>}>
        {(job) => <JobSummary job={job()} head={props.proposal.headCommit} />}
      </Show>
      <ErrorText message={task.error()} />
    </Section>
  );
}
