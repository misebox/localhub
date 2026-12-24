import { createMemo, createSignal, Errored, For, Loading, Show } from "solid-js";
import { errorMessage, getJson } from "../api/client.ts";
import type { Revision } from "../api/types.ts";
import { AuthorName } from "../components/AuthorName.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { Time } from "../components/Time.tsx";
import { itemApiPath } from "../paths.ts";
import { Dialog, DialogBody, DialogHeader, Skeleton } from "../ui";
import { useItem } from "./ItemContext.ts";

/** "edited" or "deleted"; opens the earlier texts of the item or one comment. */
export function HistoryButton(props: { label: string; comment?: number }) {
  const { item } = useItem();
  const [isOpen, setIsOpen] = createSignal(false);
  const name = () => (props.comment === undefined ? `#${item.id}` : `#${item.id}.${props.comment}`);
  const path = () => {
    const query = props.comment === undefined ? "" : `?comment=${props.comment}`;
    return itemApiPath(item.kind, item.id, `/revisions${query}`);
  };
  return (
    <>
      <button type="button" class="link-button" onClick={() => setIsOpen(true)}>
        {props.label}
      </button>
      <Dialog open={isOpen()} onClose={() => setIsOpen(false)} size="lg">
        <DialogHeader>History of {name()}</DialogHeader>
        <DialogBody>
          <Errored fallback={(error) => <ErrorText message={errorMessage(error())} />}>
            <Loading fallback={<Skeleton height="6rem" />}>
              <RevisionList path={path()} />
            </Loading>
          </Errored>
        </DialogBody>
      </Dialog>
    </>
  );
}

function RevisionList(props: { path: string }) {
  const history = createMemo(() => getJson<{ revisions: Revision[] }>(props.path));
  return (
    <ol class="revisions">
      <For each={history().revisions}>
        {(revision) => (
          <li>
            <p class="muted">
              Until <Time at={revision.replacedAt} />, changed by{" "}
              <AuthorName author={revision.replacedBy} />
            </p>
            <Show when={revision.title}>
              <p>
                <b>{revision.title}</b>
              </p>
            </Show>
            <pre>{revision.body}</pre>
          </li>
        )}
      </For>
    </ol>
  );
}
