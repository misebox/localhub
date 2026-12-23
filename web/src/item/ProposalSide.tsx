import { For, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { Proposal } from "../api/types.ts";
import { JobSummary } from "../commands/JobSummary.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { PullRequestLink } from "../components/PullRequestLink.tsx";
import { Button } from "../ui";
import { createTask } from "./createTask.ts";
import { LinkedIssues } from "./LinkedIssues.tsx";
import { isOnHead, stalenessOf } from "./proposal.ts";
import { Section } from "./SideParts.tsx";

/** The sections of the side column of a proposal. */
export function ProposalSide(props: { proposal: Proposal }) {
  return (
    <>
      <Section title="Branch" isShown={props.proposal.branch !== null}>
        <Show when={props.proposal.branch}>{(branch) => <BranchLink branch={branch()} />}</Show>
      </Section>
      <Section title="Merges into" isShown>
        <BranchLink branch={props.proposal.baseBranch} />
      </Section>
      <Section title="Pull request" isShown={props.proposal.publishedUrl !== null}>
        <Show when={props.proposal.publishedUrl}>{(url) => <PullRequestLink url={url()} />}</Show>
      </Section>
      <LinkedIssues title="Issues" issues={props.proposal.issues} path="issues" />
      <TriggerSection proposal={props.proposal} />
    </>
  );
}

/** The newest job of each trigger, and a button that runs the triggers on proposal again. */
function TriggerSection(props: { proposal: Proposal }) {
  const task = createTask();
  const canRun = () => props.proposal.state === "open" && props.proposal.branch !== null;
  return (
    <Section
      title="Triggers"
      isShown={props.proposal.jobs.length > 0 || canRun()}
      action={
        <Show when={canRun()}>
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
              job={job}
              occasion={`on ${job.event}${job.isRequired ? " (required)" : ""}`}
              head={isOnHead(job) ? props.proposal.headCommit : null}
              staleness={stalenessOf(props.proposal, job)}
            />
          )}
        </For>
      </Show>
      <ErrorText message={task.error()} />
    </Section>
  );
}
