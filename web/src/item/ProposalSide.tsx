import { For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, Proposal } from "../api/types.ts";
import { JobSummary } from "../commands/JobSummary.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { PullRequestLink } from "../components/PullRequestLink.tsx";
import { Button, SelectInput, Skeleton } from "../ui";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { LinkedIssues } from "./LinkedIssues.tsx";
import { isOnHead, listBaseChoices, listBranchChoices, stalenessOf } from "./proposal.ts";
import { Section } from "./SideParts.tsx";

/** The sections of the side column of a proposal. */
export function ProposalSide(props: { proposal: Proposal }) {
  return (
    <>
      <BranchSection proposal={props.proposal} />
      <BaseSection proposal={props.proposal} />
      <Section title="Pull request" isShown={props.proposal.publishedUrl !== null}>
        <Show when={props.proposal.publishedUrl}>{(url) => <PullRequestLink url={url()} />}</Show>
      </Section>
      <LinkedIssues title="Issues" issues={props.proposal.issues} path="issues" />
      <TriggerSection proposal={props.proposal} />
    </>
  );
}

const isEditable = (proposal: Proposal) => proposal.state === "open" && !proposal.isDeleted;

/** Its branch. On an open proposal a choice is saved at once, also for a draft without one;
 * anyone may change it. */
function BranchSection(props: { proposal: Proposal }) {
  return (
    <Section title="Branch" isShown={props.proposal.branch !== null || isEditable(props.proposal)}>
      <Show
        when={isEditable(props.proposal)}
        fallback={
          <Show when={props.proposal.branch}>{(branch) => <BranchLink branch={branch()} />}</Show>
        }
      >
        <Loading fallback={<Skeleton height="2rem" />}>
          <BranchSelect proposal={props.proposal} />
        </Loading>
      </Show>
    </Section>
  );
}

function BranchSelect(props: { proposal: Proposal }) {
  const session = useItem();
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  const change = createTask();
  const choose = (branch: string) =>
    void change.run(() => session.send("PUT", "/branch", { branch }));
  return (
    <>
      <SelectInput
        aria-label="Branch"
        size="sm"
        value={props.proposal.branch ?? ""}
        placeholder={props.proposal.branch === null ? "Choose a branch" : undefined}
        options={listBranchChoices(props.proposal, list().branches).map((name) => ({
          value: name,
          label: name,
        }))}
        disabled={change.isBusy()}
        onChange={choose}
      />
      <ErrorText message={change.error()} />
    </>
  );
}

/** The branch it merges into. On an open proposal a choice is saved at once; anyone may change it. */
function BaseSection(props: { proposal: Proposal }) {
  return (
    <Section title="Merges into" isShown>
      <Show
        when={isEditable(props.proposal)}
        fallback={<BranchLink branch={props.proposal.baseBranch} />}
      >
        <Loading fallback={<Skeleton height="2rem" />}>
          <BaseSelect proposal={props.proposal} />
        </Loading>
      </Show>
    </Section>
  );
}

function BaseSelect(props: { proposal: Proposal }) {
  const session = useItem();
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  const change = createTask();
  const choices = () =>
    listBaseChoices(
      props.proposal,
      list().branches.map(({ name }) => name),
    );
  const choose = (baseBranch: string) =>
    void change.run(() => session.send("PUT", "/base", { baseBranch }));
  return (
    <>
      <SelectInput
        aria-label="Merges into"
        size="sm"
        value={props.proposal.baseBranch}
        options={choices().map((name) => ({ value: name, label: name }))}
        disabled={change.isBusy()}
        onChange={choose}
      />
      <Show when={props.proposal.verdict}>
        <p class="muted">Another branch takes back the verdict.</p>
      </Show>
      <ErrorText message={change.error()} />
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
