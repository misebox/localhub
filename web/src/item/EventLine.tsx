import { Show } from "solid-js";
import type { ItemEvent, ItemEventKind } from "../api/types.ts";
import { AuthorName } from "../components/AuthorName.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { PullRequestLink } from "../components/PullRequestLink.tsx";
import { CommentLink } from "./CommentLink.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { Time } from "../components/Time.tsx";

const EVENT_TEXT: Readonly<Record<ItemEventKind, string>> = {
  approved: "approved",
  changes_requested: "requested changes",
  verdict_withdrawn: "withdrew the verdict",
  resolved: "resolved",
  unresolved: "unresolved",
  blocked: "marked it as blocked:",
  unblocked: "unblocked it",
  closed: "closed it",
  reopened: "reopened it",
  readied: "marked it as ready",
  drafted: "turned it into a draft",
  merged: "merged it",
  published: "published it as",
  base_changed: "changed the base branch",
  branch_started: "started",
  branch_deleted: "deleted",
  deleted: "deleted it",
  asked: "asked an agent to look at it",
  ask_cancelled: "cancelled the request",
  seen: "saw the request",
  typed: "set the type to",
  labeled: "added the label",
  unlabeled: "took off the label",
};

export function EventLine(props: { event: ItemEvent }) {
  return (
    <p class="event">
      <AuthorName author={props.event.author} />{" "}
      <Show
        when={props.event.kind === "approved" || props.event.kind === "changes_requested"}
        fallback={
          props.event.kind === "typed" && props.event.detail === null
            ? "cleared the type"
            : EVENT_TEXT[props.event.kind]
        }
      >
        <StateLabel state={props.event.kind} />
      </Show>{" "}
      <Detail event={props.event} /> <Time at={props.event.createdAt} />
    </p>
  );
}

/** "from main to dev", from the detail "main dev". */
function BaseChange(props: { detail: string }) {
  const parts = () => props.detail.split(" ");
  return (
    <>
      from <BranchLink branch={parts()[0] ?? ""} /> to <BranchLink branch={parts()[1] ?? ""} />
    </>
  );
}

/** "github.com/o/r/pull/1 into main", from the detail "<url> main"; older events have
 * only the URL. The base is on GitHub, so it is no link. */
function Published(props: { detail: string }) {
  const parts = () => props.detail.split(" ");
  return (
    <>
      <PullRequestLink url={parts()[0] ?? ""} />
      <Show when={parts()[1]}>
        {(base) => (
          <>
            {" "}
            into <code>{base()}</code>
          </>
        )}
      </Show>
    </>
  );
}

function Detail(props: { event: ItemEvent }) {
  const isBranch = () => props.event.kind.startsWith("branch_");
  return (
    <>
      <Show when={isBranch() && props.event.detail}>
        {(branch) => <BranchLink branch={branch()} />}
      </Show>
      <Show when={props.event.comment}>{(comment) => <CommentLink comment={comment()} />}</Show>
      <Show when={props.event.kind === "blocked"}>{props.event.detail}</Show>
      <Show when={props.event.kind === "typed" && props.event.detail}>
        {(type) => <span class="tag">{type()}</span>}
      </Show>
      <Show
        when={
          (props.event.kind === "labeled" || props.event.kind === "unlabeled") && props.event.detail
        }
      >
        {(name) => <span class="tag">{name()}</span>}
      </Show>
      <Show when={props.event.kind === "published" && props.event.detail}>
        {(detail) => <Published detail={detail()} />}
      </Show>
      <Show when={props.event.kind === "base_changed" && props.event.detail}>
        {(detail) => <BaseChange detail={detail()} />}
      </Show>
      <Show when={props.event.kind === "asked" && props.event.detail}>
        {(note) => <span class="agent-request-note">{note()}</span>}
      </Show>
    </>
  );
}
