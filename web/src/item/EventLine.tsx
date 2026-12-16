import { Show } from "solid-js";
import type { ItemEvent, ItemEventKind } from "../api/types.ts";
import { AuthorName } from "../components/AuthorName.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { Time } from "../components/Time.tsx";

const EVENT_TEXT: Readonly<Record<ItemEventKind, string>> = {
  approved: "approved",
  changes_requested: "requested changes",
  resolved: "resolved a comment",
  unresolved: "unresolved a comment",
  blocked: "marked it as blocked:",
  unblocked: "unblocked it",
  closed: "closed it",
  reopened: "reopened it",
  readied: "marked it as ready",
  drafted: "turned it into a draft",
  merged: "merged it",
  branch_started: "started",
  branch_deleted: "deleted",
  deleted: "deleted it",
};

export function EventLine(props: { event: ItemEvent }) {
  return (
    <p class="event">
      <AuthorName author={props.event.author} /> {EVENT_TEXT[props.event.kind]}{" "}
      <Detail event={props.event} /> <Time at={props.event.createdAt} />
    </p>
  );
}

function Detail(props: { event: ItemEvent }) {
  const isBranch = () => props.event.kind.startsWith("branch_");
  return (
    <>
      <Show when={isBranch() && props.event.detail}>
        {(branch) => <BranchLink branch={branch()} />}
      </Show>
      <Show when={props.event.kind === "blocked"}>{props.event.detail}</Show>
    </>
  );
}
