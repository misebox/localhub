import type { JSX } from "@solidjs/web";
import { useLocation, useNavigate, useParams } from "@solidjs/router";
import { createEffect, createMemo, For, Loading, Show, type Accessor } from "solid-js";
import { ApiError, getJson } from "../api/client.ts";
import type { Item, ItemKind, Proposal } from "../api/types.ts";
import { CommitList } from "../components/CommitList.tsx";
import { Tabs } from "../components/Tabs.tsx";
import { ConflictsView } from "../conflicts/ConflictsView.tsx";
import { Attachments } from "../item/Attachments.tsx";
import { Conversation } from "../item/Conversation.tsx";
import { IssueActions } from "../item/IssueActions.tsx";
import { IssueSide } from "../item/IssueSide.tsx";
import { createItemSession, ItemContext, useItem } from "../item/ItemContext.ts";
import { ItemBody, ItemHeader } from "../item/ItemHeader.tsx";
import { ProposalActions } from "../item/ProposalActions.tsx";
import { ProposalFiles } from "../item/ProposalFiles.tsx";
import { ProposalPanel } from "../item/ProposalPanel.tsx";
import { ProposalSide } from "../item/ProposalSide.tsx";
import { isSideFolded, setSideFolded } from "../item/sideFold.ts";
import { itemApiPath, itemHref } from "../paths.ts";
import { Alert, Skeleton } from "../ui";

export function IssueLayout(props: { children?: JSX.Element }) {
  return <ItemLayout kind="issue">{props.children}</ItemLayout>;
}

export function ProposalLayout(props: { children?: JSX.Element }) {
  return <ItemLayout kind="proposal">{props.children}</ItemLayout>;
}

/** The page of "/3", which does not tell the kind: it goes on to "/issues/3" or "/proposals/3". */
export function ItemByNumberPage() {
  const params = useParams<{ id: string; rest?: string }>();
  const location = useLocation();
  const navigate = useNavigate();
  const page = createMemo(async () => {
    const [id, rest] = [Number(params.id), params.rest ? `/${params.rest}` : ""];
    return itemHref(await findKind(id), id, rest);
  });
  createEffect(page, (href) =>
    navigate(`${href}${location.search}${location.hash}`, { replace: true }),
  );
  return (
    <Loading fallback={<Skeleton height="16rem" />}>
      <a href={page()}>#{params.id}</a>
    </Loading>
  );
}

/** A number that no item has is a proposal too; its page tells that there is none. */
async function findKind(id: number): Promise<ItemKind> {
  try {
    return (await getJson<Item>(itemApiPath("issue", id))).kind;
  } catch (error) {
    if (error instanceof ApiError && error.code === "not_found") return "proposal";
    throw error;
  }
}

/** The title and the tabs of an item, around the page of a tab. */
function ItemLayout(props: { kind: ItemKind; children?: JSX.Element }) {
  const params = useParams<{ project: string; id: string }>();
  return (
    <Show when={params.id ? { project: params.project, id: params.id } : null} keyed>
      {(at) => (
        <ItemFrame kind={props.kind} id={Number(at.id)}>
          {props.children}
        </ItemFrame>
      )}
    </Show>
  );
}

/** One item; another id or project gets a new one, so that no draft moves to it. */
function ItemFrame(props: { kind: ItemKind; id: number; children?: JSX.Element }) {
  const session = createItemSession((rest) => itemApiPath(props.kind, props.id, rest));
  return (
    <ItemContext value={session}>
      <Loading fallback={<Skeleton height="16rem" />}>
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
          tabs={
            <Show when={asProposal(session.item)}>
              {(proposal) => <ProposalTabs proposal={proposal()} />}
            </Show>
          }
        />
        {props.children}
      </Loading>
    </ItemContext>
  );
}

function ProposalTabs(props: { proposal: Proposal }) {
  const location = useLocation();
  const tab = (label: string, path: string) => {
    const href = itemHref("proposal", props.proposal.id, path);
    return { label, href, isCurrent: location.pathname === href };
  };
  return (
    <Tabs
      label="Proposal"
      tabs={[
        tab("Conversation", ""),
        tab(`Commits ${props.proposal.commits.length}`, "/commits"),
        tab("Files", "/files"),
        ...(props.proposal.mergeability.status === "conflicting"
          ? [tab("Conflicts", "/conflicts")]
          : []),
      ]}
    />
  );
}

export function ConversationPage() {
  const session = useItem();
  return (
    <div class={{ "item-columns": true, "is-side-folded": isSideFolded() }}>
      <div>
        <ItemBody />
        <Show when={asIssue(session.item)?.blockedReason}>
          {(reason) => <Alert variant="warning">Blocked: {reason()}</Alert>}
        </Show>
        <For each={asIssue(session.item)?.blockedBy ?? []}>
          {(id) => (
            <Alert variant="warning">
              Blocked: <a href={itemHref("issue", id)}>#{id}</a> is blocked
            </Alert>
          )}
        </For>
        <Show when={asProposal(session.item)}>
          {(proposal) => <ProposalPanel proposal={proposal()} />}
        </Show>
        <Show when={!session.item.isDeleted || session.item.attachments.length > 0}>
          <Attachments />
        </Show>
        <Conversation />
      </div>
      <aside class="side">
        <SideFoldButton />
        <Show when={asIssue(session.item)}>{(issue) => <IssueSide issue={issue()} />}</Show>
        <Show when={asProposal(session.item)}>
          {(proposal) => <ProposalSide proposal={proposal()} />}
        </Show>
      </aside>
    </div>
  );
}

const sideFoldLabel = () => (isSideFolded() ? "Show side panel" : "Hide side panel");

function SideFoldButton() {
  return (
    <button
      type="button"
      class="side-fold"
      aria-label={sideFoldLabel()}
      title={sideFoldLabel()}
      aria-expanded={isSideFolded() ? "false" : "true"}
      onClick={() => setSideFolded(!isSideFolded())}
    >
      <svg
        width="16"
        height="16"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="2"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
      >
        <rect width="18" height="18" x="3" y="3" rx="2" />
        <path d="M15 3v18" />
        <path d={isSideFolded() ? "m10 15-3-3 3-3" : "m8 9 3 3-3 3"} />
      </svg>
    </button>
  );
}

export function ProposalCommitsPage() {
  return (
    <OfProposal>
      {(proposal) => (
        <Show
          when={proposal().commits.length > 0}
          fallback={<p class="muted">There are no commits yet.</p>}
        >
          <CommitList commits={proposal().commits.toReversed()} />
        </Show>
      )}
    </OfProposal>
  );
}

export function ProposalFilesPage() {
  return <OfProposal>{(proposal) => <ProposalFiles proposal={proposal()} />}</OfProposal>;
}

export function ConflictsPage() {
  return <OfProposal>{(proposal) => <ConflictsView proposal={proposal()} />}</OfProposal>;
}

function OfProposal(props: { children: (proposal: Accessor<Proposal>) => JSX.Element }) {
  const session = useItem();
  return <Show when={asProposal(session.item)}>{(proposal) => props.children(proposal)}</Show>;
}

function asIssue(item: Item) {
  return item.kind === "issue" ? item : null;
}

function asProposal(item: Item) {
  return item.kind === "proposal" ? item : null;
}
