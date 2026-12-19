import { useLocation, useNavigate } from "@solidjs/router";
import type { JSX } from "@solidjs/web";
import { createEffect, createSignal, Show } from "solid-js";
import { AuthorName } from "../components/AuthorName.tsx";
import { CopyButton } from "../components/CopyButton.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { ItemStateLabel } from "../components/StateLabel.tsx";
import { markOf } from "../marks.ts";
import { Time } from "../components/Time.tsx";
import { itemHref } from "../paths.ts";
import { Button, TextField } from "../ui";
import { AgentRequestLine, AskAgentButton } from "./AskAgent.tsx";
import { Composer } from "./Composer.tsx";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { HistoryButton } from "./HistoryButton.tsx";
import { useItem } from "./ItemContext.ts";
import { ReactionBar } from "./ReactionBar.tsx";

/** The form that saves the title and the text. */
const EDIT_FORM = "edit-item";

/** The title and the state. `actions` change the state. */
export function ItemHeader(props: { actions?: JSX.Element }) {
  const session = useItem();
  const { item } = session;
  const location = useLocation();
  const navigate = useNavigate();
  const [isDeleting, setIsDeleting] = createSignal(false);
  const [header, setHeader] = createSignal<HTMLElement>();
  const isScrolledPast = createScrolledPast(header);
  const canChange = () => !item.isDeleted && session.isOwn(item.author);
  const kindName = () => (item.kind === "proposal" ? "Proposal" : "Issue");
  const bodyPage = () => itemHref(item.id);
  // The text, with the button to save, is only on one of the tabs.
  const shownDraft = () => (location.pathname === bodyPage() ? session.draft() : null);

  function edit(): void {
    if (!session.draft()) {
      session.setDraft({ title: item.title, body: item.body ?? "", revision: item.revision });
    }
    if (location.pathname !== bodyPage()) navigate(bodyPage());
  }

  return (
    <>
      <header class="item-header" ref={setHeader}>
        <PageTitle text={`${kindName()} #${item.id} ${item.title}`}>
          <Show
            when={shownDraft()}
            fallback={
              <>
                {item.title} <span class="id">#{item.id}</span>
              </>
            }
          >
            {(draft) => (
              <TextField
                class="title-field"
                aria-label="Title"
                form={EDIT_FORM}
                value={draft().title}
                onInput={(title) => session.setDraft({ ...draft(), title })}
              />
            )}
          </Show>
        </PageTitle>
        <div class="item-meta">
          <span class="item-kind">{kindName()}</span>
          <ItemStateLabel state={item.state} mark={markOf(item)} />
          <span>
            <AuthorName author={item.author} /> <Time at={item.createdAt} />
          </span>
          <Show when={item.revision > 0 && !item.isDeleted}>
            <HistoryButton label="edited" />
          </Show>
          <span class="actions">
            <Show when={canChange() && !shownDraft()}>
              <Button size="sm" variant="ghost" onClick={edit}>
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
      <Show when={isScrolledPast()}>
        <div class="item-bar">
          <div class="inner">
            <span class="item-kind">{kindName()}</span>
            <ItemStateLabel state={item.state} mark={markOf(item)} />
            <span class="item-bar-title">
              {item.title} <span class="id">#{item.id}</span>
            </span>
            <span class="actions">
              <AskAgentButton />
              {props.actions}
            </span>
          </div>
        </div>
      </Show>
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
  );
}

/** Height of the top bar, which covers the top of the page. */
const TOP_BAR_PX = 57;

/**
 * Whether the element has gone up under the top bar.
 * While it has, the page carries `data-item-bar`, so the parts that stick under the top bar move below the item bar.
 */
function createScrolledPast(element: () => HTMLElement | undefined): () => boolean {
  const [isPast, setIsPast] = createSignal(false);
  createEffect(element, (shown) => {
    if (!shown) return;
    const observer = new IntersectionObserver(
      ([entry]) =>
        setIsPast(
          entry ? !entry.isIntersecting && entry.boundingClientRect.top < TOP_BAR_PX : false,
        ),
      { rootMargin: `-${TOP_BAR_PX}px 0px 0px 0px` },
    );
    observer.observe(shown);
    return () => observer.disconnect();
  });
  createEffect(isPast, (past) => {
    document.documentElement.toggleAttribute("data-item-bar", past);
    return () => document.documentElement.removeAttribute("data-item-bar");
  });
  return isPast;
}

/** The text under the title, with its reactions. While it is edited, a field takes its place. */
export function ItemBody() {
  const session = useItem();
  const { item } = session;
  return (
    <>
      <Show when={session.draft()} fallback={<ItemText />}>
        {(draft) => (
          <Composer
            label="Description"
            submitLabel="Save"
            formId={EDIT_FORM}
            text={draft().body}
            rows={12}
            canBeEmpty
            isInPlace
            onInput={(body) => session.setDraft({ ...draft(), body })}
            onSubmit={async (body) => {
              const { title, revision } = draft();
              await session.send("PATCH", "", { title, body, revision });
              session.setDraft(null);
            }}
            onCancel={() => session.setDraft(null)}
          />
        )}
      </Show>
      <div class="body-footer">
        <ReactionBar reactions={item.reactions} path="" />
        <Show when={!item.isDeleted && !session.draft() && item.body}>
          {(body) => <CopyButton text={body} label={`the text of #${item.id}`} />}
        </Show>
      </div>
    </>
  );
}

function ItemText() {
  const { item } = useItem();
  return (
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
  );
}
