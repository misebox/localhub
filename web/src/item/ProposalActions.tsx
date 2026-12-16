import { Show } from "solid-js";
import type { Proposal, ProposalState } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button } from "../ui";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { stateBeforeClose } from "./proposal.ts";

export function ProposalActions(props: { proposal: Proposal }) {
  const { send } = useItem();
  const change = createTask();
  const setState = (state: ProposalState) =>
    void change.run(() => send("PUT", "/state", { state }));
  const isActive = () => props.proposal.state === "draft" || props.proposal.state === "open";

  return (
    <Show when={!props.proposal.isDeleted}>
      <ErrorText message={change.error()} />
      <Show when={props.proposal.state === "open"}>
        <Button size="sm" loading={change.isBusy()} onClick={() => setState("draft")}>
          Turn into a draft
        </Button>
      </Show>
      <Show when={isActive()}>
        <Button size="sm" loading={change.isBusy()} onClick={() => setState("closed")}>
          Close proposal
        </Button>
      </Show>
      <Show when={props.proposal.state === "closed"}>
        <Button
          size="sm"
          loading={change.isBusy()}
          onClick={() => setState(stateBeforeClose(props.proposal.events))}
        >
          Reopen
        </Button>
      </Show>
    </Show>
  );
}
