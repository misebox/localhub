import { useParams } from "@solidjs/router";
import { Loading, Show } from "solid-js";
import type { Item } from "../api/types.ts";
import { Attachments } from "../item/Attachments.tsx";
import { Conversation } from "../item/Conversation.tsx";
import { IssueActions } from "../item/IssueActions.tsx";
import { IssueSide } from "../item/IssueSide.tsx";
import { createItemSession, ItemContext } from "../item/ItemContext.ts";
import { ItemHeader } from "../item/ItemHeader.tsx";
import { ProposalActions } from "../item/ProposalActions.tsx";
import { ProposalPanel } from "../item/ProposalPanel.tsx";
import { ProposalSide } from "../item/ProposalSide.tsx";
import { Alert, Skeleton } from "../ui";

export function ItemPage() {
  const params = useParams<{ id: string }>();
  return (
    <Show when={params.id} keyed>
      {(id) => <ItemView id={id} />}
    </Show>
  );
}

/** One item; another id gets a new one, so that no draft moves to it. */
function ItemView(props: { id: string }) {
  const session = createItemSession(() => props.id);
  return (
    <ItemContext value={session}>
      <Loading fallback={<Skeleton height="16rem" />}>
        <div class="item-columns">
          <div>
            <ItemHeader
              actions={
                <>
                  <Show when={asIssue(session.item)}>
                    {(issue) => <IssueActions issue={issue()} />}
                  </Show>
                  <Show when={asProposal(session.item)}>
                    {(proposal) => <ProposalActions proposal={proposal()} />}
                  </Show>
                </>
              }
            />
            <Show when={asIssue(session.item)?.blockedReason}>
              {(reason) => <Alert variant="warning">Blocked: {reason()}</Alert>}
            </Show>
            <Show when={asProposal(session.item)}>
              {(proposal) => <ProposalPanel proposal={proposal()} />}
            </Show>
            <Show when={!session.item.isDeleted || session.item.attachments.length > 0}>
              <Attachments />
            </Show>
            <Conversation />
          </div>
          <Show when={asIssue(session.item)}>{(issue) => <IssueSide issue={issue()} />}</Show>
          <Show when={asProposal(session.item)}>
            {(proposal) => <ProposalSide proposal={proposal()} />}
          </Show>
        </div>
      </Loading>
    </ItemContext>
  );
}

function asIssue(item: Item) {
  return item.kind === "issue" ? item : null;
}

function asProposal(item: Item) {
  return item.kind === "proposal" ? item : null;
}
