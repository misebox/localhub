import { createSignal, Show } from "solid-js";
import type { Issue, ItemState } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button, TextField } from "../ui";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";

export function IssueActions(props: { issue: Issue }) {
  const { send } = useItem();
  const change = createTask();
  const [isBlocking, setIsBlocking] = createSignal(false);
  const [reason, setReason] = createSignal("");
  const setState = (state: ItemState) => void change.run(() => send("PUT", "/state", { state }));
  const isOpen = () => props.issue.state === "open";

  return (
    <Show when={!props.issue.isDeleted}>
      <ErrorText message={change.error()} />
      <Show when={isOpen() && props.issue.blockedReason === null}>
        <Button size="sm" onClick={() => setIsBlocking(true)}>
          Block
        </Button>
      </Show>
      <Show when={props.issue.blockedReason !== null}>
        <Button
          size="sm"
          loading={change.isBusy()}
          onClick={() => void change.run(() => send("PUT", "/blocked", { blockedReason: null }))}
        >
          Unblock
        </Button>
      </Show>
      <Show
        when={!isOpen()}
        fallback={
          <Button size="sm" loading={change.isBusy()} onClick={() => setState("closed")}>
            Close issue
          </Button>
        }
      >
        <Button size="sm" loading={change.isBusy()} onClick={() => setState("open")}>
          Reopen
        </Button>
      </Show>
      <ConfirmDialog
        open={isBlocking()}
        title={`Block #${props.issue.id}`}
        confirmLabel="Block"
        isDisabled={reason().trim() === ""}
        onConfirm={async () => {
          await send("PUT", "/blocked", { blockedReason: reason() });
          setReason("");
        }}
        onClose={() => setIsBlocking(false)}
      >
        <TextField label="Reason" value={reason()} onInput={setReason} />
      </ConfirmDialog>
    </Show>
  );
}
