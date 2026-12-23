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

/** The title and the state. `actions` change the state. `tabs` stick under the header. */
export function ItemHeader(props: { actions?: JSX.Element; tabs?: JSX.Element }) {
  const session = useItem();
  const { item } = session;
  const location = useLocation();
  const navigate = useNavigate();
  const [isDeleting, setIsDeleting] = createSignal(false);
  const [parts, setParts] = createSignal<ShrinkParts>({});
  const canEdit = () => !item.isDeleted && session.canEdit(item.author);
  const canDelete = () => !item.isDeleted && session.isOwn(item.author);
  const kindName = () => (item.kind === "proposal" ? "Proposal" : "Issue");
  const bodyPage = () => itemHref(item.kind, item.id);
  // The text, with the button to save, is only on one of the tabs.
  const shownDraft = () => (location.pathname === bodyPage() ? session.draft() : null);

  createShrinking(parts);

  function edit(): void {
    if (!session.draft()) {
      session.setDraft({ title: item.title, body: item.body ?? "", revision: item.revision });
    }
    if (location.pathname !== bodyPage()) navigate(bodyPage());
  }

  return (
    <>
      <div ref={(start) => setParts((old) => ({ ...old, start }))} />
      <header
        class={shownDraft() ? "item-header is-editing" : "item-header"}
        ref={(header) => setParts((old) => ({ ...old, header }))}
      >
        <PageTitle text={`${kindName()} #${item.id} ${item.title}`}>
          <Show
            when={shownDraft()}
            fallback={
              <>
                <span class="item-title-marks" aria-hidden="true">
                  <span class="item-kind">{kindName()}</span>
                  <ItemStateLabel state={item.state} mark={markOf(item)} />
                </span>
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
        <div class="item-meta" ref={(meta) => setParts((old) => ({ ...old, meta }))}>
          <span class="item-kind">{kindName()}</span>
          <ItemStateLabel state={item.state} mark={markOf(item)} />
          <span>
            <AuthorName author={item.author} /> <Time at={item.createdAt} />
          </span>
          <Show when={item.revision > 0 && !item.isDeleted}>
            <HistoryButton label="edited" />
          </Show>
          <Show when={canEdit() && !shownDraft()}>
            <span class="actions">
              <Button size="sm" variant="ghost" onClick={edit}>
                Edit
              </Button>
              <Show when={canDelete()}>
                <Button size="sm" variant="ghost" onClick={() => setIsDeleting(true)}>
                  Delete
                </Button>
              </Show>
            </span>
          </Show>
        </div>
        <span
          class="actions item-state-actions"
          ref={(actions) => setParts((old) => ({ ...old, actions }))}
        >
          <AskAgentButton />
          {props.actions}
        </span>
        <AgentRequestLine />
      </header>
      <div ref={(spacer) => setParts((old) => ({ ...old, spacer }))} />
      <div class="item-tabs" ref={(tabs) => setParts((old) => ({ ...old, tabs }))}>
        {props.tabs}
      </div>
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

/** Height of the top bar, which covers the top of the page: `--top-bar` in the styles. */
function topBarPx(): number {
  return Number.parseFloat(
    getComputedStyle(document.documentElement).getPropertyValue("--top-bar"),
  );
}

/** Height of the header once it has shrunk all the way. */
const SHRUNK_PX = 48;

/** Where the state buttons sit in the shrunk header: in the middle of its height. */
const SHRUNK_ACTIONS_TOP_PX = 10;

interface ShrinkParts {
  /** An empty element where the header starts, which does not move with it. */
  start?: HTMLElement;
  header?: HTMLElement;
  meta?: HTMLElement;
  actions?: HTMLElement;
  /** Takes the room the header gives up, so the page under it does not move. */
  spacer?: HTMLElement;
  /** Sticks right under the header; empty when the item has no tabs. */
  tabs?: HTMLElement;
}

/**
 * The header sticks under the top bar and gets shorter by as much as the page has scrolled past it,
 * down to one line of title and buttons. `--shrink` goes from 0 to 1 for the styles.
 * The page carries `--item-head`, the height of the header, so the tabs stick under it, and `--item-tabs`, their height.
 * `--item-bar` is the height of the shrunk header and the tabs, which cover the top of what a link scrolls to.
 * While it is shrunk, the page carries `data-item-bar`, so the parts that stick under the top bar move below both.
 */
function createShrinking(parts: () => ShrinkParts): void {
  createEffect(parts, ({ start, header, meta, actions, spacer, tabs }) => {
    if (!start || !header || !meta || !actions || !spacer || !tabs) return;
    return followScroll({ start, header, meta, actions, spacer, tabs });
  });
}

/** Lays the header out for the scroll now, and again at each scroll and resize until the returned function stops it. */
function followScroll({
  start,
  header,
  meta,
  actions,
  spacer,
  tabs,
}: Required<ShrinkParts>): () => void {
  const root = document.documentElement;
  let frame = 0;

  // Measures the header as it is, then shrinks it by how far the page has scrolled past its start.
  function layout(): void {
    frame = 0;
    root.removeAttribute("data-item-bar");
    header.style.removeProperty("height");
    header.style.setProperty("--shrink", "0");
    spacer.style.height = "0px";
    const fullHeight = header.offsetHeight;
    const actionsTop = meta.offsetTop;
    const scrolled = Math.max(0, topBarPx() - start.getBoundingClientRect().top);
    const isEditing = header.classList.contains("is-editing");
    const isShrinking = scrolled > 0 && !isEditing;
    const height = isShrinking ? Math.max(SHRUNK_PX, fullHeight - scrolled) : fullHeight;
    const shrink = Math.min(1, (fullHeight - height) / Math.max(1, fullHeight - SHRUNK_PX));
    header.style.setProperty("--shrink", String(shrink));
    header.style.setProperty("--actions-width", `${actions.offsetWidth}px`);
    header.style.setProperty(
      "--actions-top",
      `${actionsTop + (SHRUNK_ACTIONS_TOP_PX - actionsTop) * shrink}px`,
    );
    if (isShrinking) header.style.height = `${height}px`;
    spacer.style.height = `${fullHeight - height}px`;
    root.toggleAttribute("data-item-bar", isShrinking);
    // A header being edited scrolls away, so the tabs stick right under the top bar.
    root.style.setProperty("--item-head", `${isEditing ? 0 : height}px`);
    root.style.setProperty("--item-tabs", `${tabs.offsetHeight}px`);
    root.style.setProperty("--item-bar", `${(isEditing ? 0 : SHRUNK_PX) + tabs.offsetHeight}px`);
  }

  function schedule(): void {
    if (frame === 0) frame = requestAnimationFrame(layout);
  }

  layout();
  const resized = new ResizeObserver(schedule);
  resized.observe(meta);
  resized.observe(actions);
  resized.observe(tabs);
  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", schedule);
  return () => {
    cancelAnimationFrame(frame);
    resized.disconnect();
    window.removeEventListener("scroll", schedule);
    window.removeEventListener("resize", schedule);
    root.removeAttribute("data-item-bar");
    root.style.removeProperty("--item-head");
    root.style.removeProperty("--item-tabs");
    root.style.removeProperty("--item-bar");
  };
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
