import type { JSX } from "@solidjs/web";
import { createSignal, Show } from "solid-js";
import type { Comment } from "../api/types.ts";
import { AuthorName } from "../components/AuthorName.tsx";
import { CopyButton } from "../components/CopyButton.tsx";
import { Time } from "../components/Time.tsx";
import { Button } from "../ui";
import { CodeExcerpt } from "./CodeExcerpt.tsx";
import { CommentLink } from "./CommentLink.tsx";
import { Composer } from "./Composer.tsx";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { HistoryButton } from "./HistoryButton.tsx";
import { useItem } from "./ItemContext.ts";
import { ReactionBar } from "./ReactionBar.tsx";

interface CommentCardProps {
  comment: Comment;
  isTarget: boolean;
  showsCode?: boolean | undefined;
  /** Buttons after Edit and Delete. */
  actions?: JSX.Element;
  /** The button at the right of the reactions. */
  reply?: JSX.Element;
}

export function CommentCard(props: CommentCardProps) {
  const session = useItem();
  // What the text was when editing began, so that a newer one is not lost.
  const [edited, setEdited] = createSignal<{ body: string; revision: number } | null>(null);
  const [isDeleting, setIsDeleting] = createSignal(false);
  const path = () => `/comments/${props.comment.number}`;
  const isLive = () => !props.comment.isDeleted && !session.item.isDeleted;
  const canEdit = () => isLive() && session.canEdit(props.comment.author);
  const canDelete = () => isLive() && session.isOwn(props.comment.author);

  return (
    <article class={["comment", { "is-target": props.isTarget }]} id={String(props.comment.number)}>
      <header>
        <AuthorName author={props.comment.author} />
        <CommentLink comment={props.comment.number} />
        <Time at={props.comment.createdAt} />
        <Show when={props.comment.category}>
          <span class="tag">{props.comment.category}</span>
        </Show>
        <Show when={props.comment.revision > 0 && !props.comment.isDeleted}>
          <HistoryButton label="edited" comment={props.comment.number} />
        </Show>
        <span class="actions">
          <Show when={canEdit() && !edited()}>
            <Button
              size="sm"
              variant="ghost"
              onClick={() =>
                setEdited({ body: props.comment.body ?? "", revision: props.comment.revision })
              }
            >
              Edit
            </Button>
            <Show when={canDelete()}>
              <Button size="sm" variant="ghost" onClick={() => setIsDeleting(true)}>
                Delete
              </Button>
            </Show>
          </Show>
          {props.actions}
        </span>
      </header>
      <Show when={props.showsCode !== false && props.comment.position}>
        {(position) => <CodeExcerpt position={position()} commit={props.comment.commit} />}
      </Show>
      <Show
        when={edited()}
        fallback={
          <Show
            when={!props.comment.isDeleted}
            fallback={
              <p class="muted">
                This comment is <HistoryButton label="deleted" comment={props.comment.number} />.
              </p>
            }
          >
            <div class="prose" innerHTML={props.comment.bodyHtml ?? ""} />
          </Show>
        }
      >
        {(start) => (
          <Composer
            label="Edit the comment"
            submitLabel="Save"
            text={start().body}
            isInPlace
            onSubmit={async (body) => {
              await session.send("PATCH", path(), { body, revision: start().revision });
              setEdited(null);
            }}
            onCancel={() => setEdited(null)}
          />
        )}
      </Show>
      <footer>
        <Show when={!props.comment.isDeleted}>
          <ReactionBar reactions={props.comment.reactions} path={path()} />
        </Show>
        <Show when={!props.comment.isDeleted && !edited()}>
          <CopyButton
            text={() => props.comment.body ?? ""}
            label={`comment #${session.item.id}.${props.comment.number}`}
          />
        </Show>
        {props.reply}
      </footer>
      <ConfirmDialog
        open={isDeleting()}
        title="Delete the comment?"
        confirmLabel="Delete"
        variant="danger"
        onConfirm={() => session.send("DELETE", path())}
        onClose={() => setIsDeleting(false)}
      >
        <p>Its text stays in the history. Replies are kept.</p>
      </ConfirmDialog>
    </article>
  );
}
