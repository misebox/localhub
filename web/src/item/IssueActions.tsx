import { createSignal, Show } from "solid-js";
import type { Issue } from "../api/types.ts";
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
  const setState = (state: string) => void change.run(() => send("PUT", "/state", { state }));

  return (
    <Show when={!props.issue.isDeleted}>
      <ErrorText message={change.error()} />
      <Show when={props.issue.state === "open"}>
        <Button size="sm" onClick={() => setIsBlocking(true)}>
          Block
        </Button>
      </Show>
      <Show when={props.issue.state === "blocked"}>
        <Button size="sm" loading={change.isBusy()} onClick={() => setState("open")}>
          Unblock
        </Button>
      </Show>
      <Show
        when={props.issue.state === "closed"}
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
          await send("PUT", "/state", { state: "blocked", reason: reason() });
          setReason("");
        }}
        onClose={() => setIsBlocking(false)}
      >
        <TextField label="Reason" value={reason()} onInput={setReason} />
      </ConfirmDialog>
    </Show>
  );
}
