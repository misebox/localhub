import { For, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { Job, Proposal } from "../api/types.ts";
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
      <TriggerSection proposal={props.proposal} />
    </aside>
  );
}

/** Whether a job runs on the newest commit of its proposal, so a new commit makes it old. */
const isOnHead = (job: Job) => job.event === "proposal" || job.event === "approved";

/** The newest job of each trigger, and a button that runs the triggers on proposal again. */
function TriggerSection(props: { proposal: Proposal }) {
  const task = createTask();
  const isActive = () => props.proposal.state === "open" || props.proposal.state === "draft";
  return (
    <Section
      title="Triggers"
      isShown={props.proposal.jobs.length > 0 || (isActive() && props.proposal.branch !== null)}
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
      <Show when={props.proposal.jobs.length > 0} fallback={<p class="muted">None has run.</p>}>
        <For each={props.proposal.jobs}>
          {(job) => (
            <JobSummary
              title={`${job.trigger} on ${job.event}${job.isRequired ? " (required)" : ""}`}
              job={job}
              head={isOnHead(job) ? props.proposal.headCommit : null}
            />
          )}
        </For>
      </Show>
      <ErrorText message={task.error()} />
    </Section>
  );
}
