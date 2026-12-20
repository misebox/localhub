import { createSignal, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, Proposal } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button, Select, Skeleton } from "../ui";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";

/** Gives a proposal a branch: one that has none, or whose branch was renamed. */
export function BranchPicker(props: { proposal: Proposal }) {
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  return (
    <Loading fallback={<Skeleton height="4rem" />}>
      <PickerForm proposal={props.proposal} branches={list().branches} />
    </Loading>
  );
}

function PickerForm(props: { proposal: Proposal; branches: readonly Branch[] }) {
  const { send } = useItem();
  const change = createTask();
  const [picked, setPicked] = createSignal("");
  const candidates = () =>
    props.branches.filter(
      ({ name, proposal }) => name !== props.proposal.baseBranch && proposal === null,
    );
  return (
    <Show
      when={candidates().length > 0}
      fallback={<p class="muted">There is no branch without an open proposal.</p>}
    >
      <Select
        label="Branch"
        value={picked()}
        options={[
          { value: "", label: "Choose a branch" },
          ...candidates().map(({ name }) => ({ value: name, label: name })),
        ]}
        onChange={setPicked}
      />
      <ErrorText message={change.error()} />
      <div class="panel-buttons">
        <Button
          disabled={picked() === ""}
          loading={change.isBusy()}
          onClick={() => void change.run(() => send("PUT", "/branch", { branch: picked() }))}
        >
          Set branch
        </Button>
      </div>
    </Show>
  );
}
