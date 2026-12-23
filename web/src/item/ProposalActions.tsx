import { Show } from "solid-js";
import type { ItemState, Proposal } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button } from "../ui";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";

export function ProposalActions(props: { proposal: Proposal }) {
  const { send } = useItem();
  const change = createTask();
  const setState = (state: ItemState) => void change.run(() => send("PUT", "/state", { state }));
  const isOpen = () => props.proposal.state === "open";

  return (
    <Show when={!props.proposal.isDeleted}>
      <ErrorText message={change.error()} />
      <Show when={isOpen() && !props.proposal.isDraft && props.proposal.publishedUrl === null}>
        <Button
          size="sm"
          loading={change.isBusy()}
          onClick={() => void change.run(() => send("PUT", "/draft", { isDraft: true }))}
        >
          Turn into a draft
        </Button>
      </Show>
      <Show when={isOpen()}>
        <Button size="sm" loading={change.isBusy()} onClick={() => setState("closed")}>
          Close proposal
        </Button>
      </Show>
      <Show when={!isOpen() && !props.proposal.isMerged}>
        <Button size="sm" loading={change.isBusy()} onClick={() => setState("open")}>
          Reopen
        </Button>
      </Show>
    </Show>
  );
}
