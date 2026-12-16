import { createSignal, Show } from "solid-js";
import { AuthorName } from "../components/AuthorName.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { Time } from "../components/Time.tsx";
import { Button, TextArea } from "../ui";
import { findAgentRequest } from "./agentRequest.ts";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";

/** Asks an agent to look at the item. Off while a request waits. */
export function AskAgentButton() {
  const { item, send } = useItem();
  const [isAsking, setIsAsking] = createSignal(false);
  const [note, setNote] = createSignal("");
  const isWaiting = () => findAgentRequest(item)?.seen === null;

  return (
    <Show when={!item.isDeleted && !isWaiting()}>
      <Button size="sm" onClick={() => setIsAsking(true)}>
        Ask agent
      </Button>
      <ConfirmDialog
        open={isAsking()}
        title={`Ask an agent to look at #${item.id}`}
        confirmLabel="Ask"
        onConfirm={async () => {
          await send("POST", "/ask", { note: note() });
          setNote("");
        }}
        onClose={() => setIsAsking(false)}
      >
        <TextArea
          aria-label="Note (optional)"
          placeholder="Note (optional)"
          rows={3}
          value={note()}
          onInput={setNote}
          onKeyDown={(event) => {
            if (event.key !== "Enter" || !(event.metaKey || event.ctrlKey)) return;
            event.preventDefault();
            event.currentTarget.form?.requestSubmit();
          }}
        />
      </ConfirmDialog>
    </Show>
  );
}

/** Where the last request stands. */
export function AgentRequestLine() {
  const { item, send } = useItem();
  const cancellation = createTask();
  return (
    <Show when={!item.isDeleted && findAgentRequest(item)}>
      {(request) => (
        <div class="agent-request">
          <Show
            when={request().seen}
            fallback={
              <>
                <span class="label s-waiting">waiting for agent</span>
                <Button
                  size="sm"
                  variant="ghost"
                  loading={cancellation.isBusy()}
                  onClick={() => void cancellation.run(() => send("DELETE", "/ask"))}
                >
                  Cancel request
                </Button>
              </>
            }
          >
            {(seen) => (
              <span>
                Seen by <AuthorName author={seen().author} /> <Time at={seen().createdAt} />
              </span>
            )}
          </Show>
          <Show when={request().asked.detail}>
            {(text) => <span class="agent-request-note">{text()}</span>}
          </Show>
          <ErrorText message={cancellation.error()} />
        </div>
      )}
    </Show>
  );
}
