import { createSignal, For, Show } from "solid-js";
import { AuthorName } from "../components/AuthorName.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { Time } from "../components/Time.tsx";
import { Button } from "../ui";
import { CommentCard } from "./CommentCard.tsx";
import { Composer } from "./Composer.tsx";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { quoteText, selectedText } from "./quote.ts";
import { isUnresolved, type Thread } from "./timeline.ts";

interface ThreadViewProps {
  thread: Thread;
  /** The comment in the URL. */
  target: number | null;
  /** False where the code is next to the thread. */
  showsCode?: boolean;
  onResolved: () => void;
}

/** A comment and its replies. A resolved thread is folded until it is opened or in the URL. */
export function ThreadView(props: ThreadViewProps) {
  const session = useItem();
  /** The text a reply starts with; null while there is no reply field. */
  const [replyDraft, setReplyDraft] = createSignal<string | null>(null);
  const resolution = createTask();
  const hasTarget = () =>
    [props.thread.root, ...props.thread.replies].some((c) => c.number === props.target);
  const [isOpen, setIsOpen] = createSignal(() => !props.thread.root.isResolved || hasTarget());

  async function setResolved(resolved: boolean): Promise<void> {
    const path = `/comments/${props.thread.root.number}/resolved`;
    const isDone = await resolution.run(() => session.send("PUT", path, { resolved }));
    if (isDone && resolved) props.onResolved();
  }

  const lastComment = () => props.thread.replies.at(-1) ?? props.thread.root;

  let section: HTMLElement | undefined;

  /** Stands on the last comment only, as a thread has one place to reply. */
  function ReplyButton(own: { comment: number }) {
    return (
      <Show
        when={
          own.comment === lastComment().number && replyDraft() === null && !session.item.isDeleted
        }
      >
        <Button
          size="sm"
          variant="ghost"
          class="push-end"
          // Keeps the selection until the click reads it.
          onMouseDown={(event) => event.preventDefault()}
          onClick={() => setReplyDraft(section ? quoteText(selectedText(section)) : "")}
        >
          Reply
        </Button>
      </Show>
    );
  }

  return (
    <section
      ref={(element) => (section = element)}
      class={["thread", { "is-current": hasTarget(), "is-resolved": props.thread.root.isResolved }]}
    >
      <Show when={props.thread.root.isResolved}>
        <div class="resolved-bar">
          <span class="label s-approved">resolved</span>
          <Show when={props.thread.resolution}>
            {(event) => (
              <>
                <AuthorName author={event().author} />
                <Time at={event().createdAt} />
              </>
            )}
          </Show>
          <Show when={!isOpen()}>
            <span class="excerpt">
              #{session.item.id}.{props.thread.root.number} {props.thread.root.body}
            </span>
          </Show>
          <Button
            size="sm"
            variant="ghost"
            class="push-end"
            aria-expanded={isOpen() ? "true" : "false"}
            onClick={() => setIsOpen((open) => !open)}
          >
            {isOpen() ? "Hide" : "Show"}
          </Button>
        </div>
      </Show>
      <Show when={isOpen()}>
        <CommentCard
          comment={props.thread.root}
          isTarget={props.target === props.thread.root.number}
          showsCode={props.showsCode}
          reply={<ReplyButton comment={props.thread.root.number} />}
          actions={
            <Show when={!session.item.isDeleted}>
              <Show when={session.item.kind === "proposal" && isUnresolved(props.thread)}>
                <Button
                  size="sm"
                  loading={resolution.isBusy()}
                  onClick={() => void setResolved(true)}
                >
                  Resolve
                </Button>
              </Show>
              <Show when={props.thread.root.isResolved && !props.thread.root.isDeleted}>
                <Button
                  size="sm"
                  loading={resolution.isBusy()}
                  onClick={() => void setResolved(false)}
                >
                  Unresolve
                </Button>
              </Show>
            </Show>
          }
        />
        <ErrorText message={resolution.error()} />
        <Show when={props.thread.replies.length > 0}>
          <div class="replies">
            <For each={props.thread.replies} keyed={(reply) => reply.number}>
              {(reply) => (
                <CommentCard
                  comment={reply()}
                  isTarget={props.target === reply().number}
                  reply={<ReplyButton comment={reply().number} />}
                />
              )}
            </For>
          </div>
        </Show>
        <Show when={!session.item.isDeleted && replyDraft() !== null}>
          <Composer
            label="Reply"
            submitLabel="Reply"
            text={replyDraft() ?? ""}
            rows={3}
            autofocus
            onSubmit={async (body) => {
              const parent = props.thread.root.number;
              await session.send("POST", "/comments", { body, parent });
              setReplyDraft(null);
            }}
            onCancel={() => setReplyDraft(null)}
          />
        </Show>
      </Show>
    </section>
  );
}
