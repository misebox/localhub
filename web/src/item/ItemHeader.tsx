import type { JSX } from "@solidjs/web";
import { createSignal, Show } from "solid-js";
import { AuthorName } from "../components/AuthorName.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { Time } from "../components/Time.tsx";
import { Button, TextField } from "../ui";
import { AgentRequestLine, AskAgentButton } from "./AskAgent.tsx";
import { Composer } from "./Composer.tsx";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { HistoryButton } from "./HistoryButton.tsx";
import { useItem } from "./ItemContext.ts";
import { ReactionBar } from "./ReactionBar.tsx";

interface EditedText {
  title: string;
  body: string;
  revision: number;
}

/** The title and the state. `actions` change the state. */
export function ItemHeader(props: { actions?: JSX.Element }) {
  const session = useItem();
  const { item } = session;
  const [edited, setEdited] = createSignal<EditedText | null>(null);
  const [isDeleting, setIsDeleting] = createSignal(false);
  const canChange = () => !item.isDeleted && session.isOwn(item.author);

  return (
    <Show
      when={edited()}
      fallback={
        <>
          <header class="item-header">
            <PageTitle text={`#${item.id} ${item.title}`}>
              {item.title} <span class="id">#{item.id}</span>
            </PageTitle>
            <div class="item-meta">
              <StateLabel state={item.state} />
              <span>
                <AuthorName author={item.author} /> <Time at={item.createdAt} />
              </span>
              <Show when={item.revision > 0 && !item.isDeleted}>
                <HistoryButton label="edited" />
              </Show>
              <span class="actions">
                <Show when={canChange()}>
                  <Button
                    size="sm"
                    variant="ghost"
                    onClick={() =>
                      setEdited({
                        title: item.title,
                        body: item.body ?? "",
                        revision: item.revision,
                      })
                    }
                  >
                    Edit
                  </Button>
                  <Button size="sm" variant="ghost" onClick={() => setIsDeleting(true)}>
                    Delete
                  </Button>
                </Show>
                <AskAgentButton />
                {props.actions}
              </span>
            </div>
            <AgentRequestLine />
          </header>
          <ConfirmDialog
            open={isDeleting()}
            title={`Delete #${item.id}?`}
            confirmLabel="Delete"
            variant="danger"
            onConfirm={() => session.send("DELETE", "")}
            onClose={() => setIsDeleting(false)}
          >
            <p>
              It leaves the lists and cannot be edited again. Its text stays in the history and its
              branches are kept.
            </p>
          </ConfirmDialog>
        </>
      }
    >
      {(start) => <ItemEditor start={start()} onClose={() => setEdited(null)} />}
    </Show>
  );
}

/** The text under the title, with its reactions. */
export function ItemBody() {
  const { item } = useItem();
  return (
    <>
      <Show
        when={!item.isDeleted}
        fallback={
          <p class="muted">
            This {item.kind} is <HistoryButton label="deleted" />.
          </p>
        }
      >
        <Show when={item.bodyHtml} fallback={<p class="muted">No description</p>}>
          <div class="prose" innerHTML={item.bodyHtml ?? ""} />
        </Show>
      </Show>
      <ReactionBar reactions={item.reactions} path="" />
    </>
  );
}

function ItemEditor(props: { start: EditedText; onClose: () => void }) {
  const session = useItem();
  const [title, setTitle] = createSignal(() => props.start.title);
  return (
    <div class="item-editor">
      <TextField label="Title" value={title()} onInput={setTitle} />
      <Composer
        label="Description"
        submitLabel="Save"
        text={props.start.body}
        rows={12}
        canBeEmpty
        autofocus
        onSubmit={async (body) => {
          const { revision } = props.start;
          await session.send("PATCH", "", { title: title(), body, revision });
          props.onClose();
        }}
        onCancel={() => props.onClose()}
      />
    </div>
  );
}
