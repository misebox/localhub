import { useLocation, useNavigate } from "@solidjs/router";
import { createMemo, createProjection, createSignal, For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Proposal, ProposalDiff } from "../api/types.ts";
import { createLoadedFiles } from "../diff/createLoadedFiles.ts";
import { createViewedFiles } from "../diff/createViewedFiles.ts";
import { DiffView, type LinePlace } from "../diff/DiffView.tsx";
import { itemHref } from "../paths.ts";
import { Select, Skeleton, type SelectOption } from "../ui";
import { CommentNav } from "./CommentNav.tsx";
import { Composer } from "./Composer.tsx";
import { createCommentTarget } from "./createCommentTarget.ts";
import { useItem } from "./ItemContext.ts";
import { ProposalPanel } from "./ProposalPanel.tsx";
import { ThreadView } from "./ThreadView.tsx";
import { lineKey, placeThreads } from "./threadPlaces.ts";
import { listThreads, type Thread } from "./timeline.ts";

/** The changes of a proposal, and the bar to review them. Those of the newest commit take comments. */
export function ProposalFiles(props: { proposal: Proposal }) {
  const location = useLocation();
  const navigate = useNavigate();

  const range = createMemo(() => {
    const params = new URLSearchParams(location.search);
    return { from: params.get("from") ?? "", to: params.get("to") ?? "" };
  });
  const show = (change: Partial<CommitRange>) =>
    navigate(`${location.pathname}?${toSearch({ ...range(), ...change })}`, { scroll: false });
  const path = () => `/api/proposals/${props.proposal.id}/diff?${toSearch(range())}`;

  return (
    <Show
      when={props.proposal.headCommit !== null}
      fallback={<p class="muted">There are no commits yet.</p>}
    >
      <div class="filters">
        <CommitSelect
          label="From"
          first={props.proposal.baseBranch}
          value={range().from}
          proposal={props.proposal}
          onChange={(from) => show({ from })}
        />
        <CommitSelect
          label="To"
          first="Newest commit"
          value={range().to}
          proposal={props.proposal}
          onChange={(to) => show({ to })}
        />
      </div>
      <Loading fallback={<Skeleton height="16rem" />}>
        <ProposalChanges proposal={props.proposal} path={path()} />
      </Loading>
    </Show>
  );
}

function ProposalChanges(props: { proposal: Proposal; path: string }) {
  const session = useItem();
  const diff = createRemote<ProposalDiff>(() => props.path);
  const loaded = createLoadedFiles(
    () => props.path,
    () => diff().files,
  );
  const viewed = createViewedFiles(() => `${session.repository.name}:${props.proposal.id}`);
  const [writingAt, setWritingAt] = createSignal<LinePlace | null>(() => {
    void props.path;
    return null;
  });

  const isNewest = () => diff().to === props.proposal.headCommit;
  const places = createMemo(() =>
    placeThreads(listThreads(props.proposal), isNewest() ? loaded.files() : []),
  );
  const { target, goTo, goToNextUnresolved } = createCommentTarget(() => places().shown);
  const isWritingAt = ({ path, line }: LinePlace) =>
    writingAt()?.path === path && writingAt()?.line === line;

  function Threads(own: { threads: readonly Thread[]; showsCode: boolean }) {
    return (
      <For each={own.threads} keyed={(thread) => thread.root.number}>
        {(thread) => (
          <ThreadView
            thread={thread()}
            target={target()}
            showsCode={own.showsCode}
            onResolved={() => goToNextUnresolved(thread().root.number)}
          />
        )}
      </For>
    );
  }

  return (
    <>
      <DiffView
        files={loaded.files()}
        commit={diff().to}
        viewed={viewed}
        onLoad={loaded.load}
        isEager={(path) => places().filesWithLineThreads.has(path)}
        onPickLine={!props.proposal.isDeleted && isNewest() ? setWritingAt : undefined}
        top={(path) => (
          <Show when={places().onFile.get(path)}>
            {(threads) => (
              <div class="file-notes">
                <Threads threads={threads()} showsCode />
              </div>
            )}
          </Show>
        )}
        below={(place) => {
          const threads = () => places().onLine.get(lineKey(place.path, place.line)) ?? [];
          return (
            <Show when={threads().length > 0 || isWritingAt(place)}>
              <tr class="line-notes">
                <td colspan="3">
                  <Threads threads={threads()} showsCode={false} />
                  <Show when={isWritingAt(place)}>
                    <Composer
                      label={`Comment on ${place.path}:${place.line}`}
                      submitLabel="Comment"
                      rows={3}
                      autofocus
                      onSubmit={async (body) => {
                        const commit = diff().to;
                        await session.send("POST", "/comments", { body, commit, position: place });
                        setWritingAt(null);
                      }}
                      onCancel={() => setWritingAt(null)}
                    />
                  </Show>
                </td>
              </tr>
            </Show>
          );
        }}
      />
      <div class="review-bar">
        <Show when={places().shown.length > 0}>
          <CommentNav threads={places().shown} target={target()} onMove={goTo} />
        </Show>
        <Show when={places().unresolvedElsewhere[0]}>
          {(first) => (
            <a href={itemHref("proposal", props.proposal.id, `#${first().root.number}`)}>
              {places().unresolvedElsewhere.length} unresolved in Conversation
            </a>
          )}
        </Show>
        <ProposalPanel proposal={props.proposal} isCompact />
      </div>
    </>
  );
}

interface CommitRange {
  from: string;
  to: string;
}

function toSearch(range: CommitRange): string {
  const chosen = Object.entries(range).filter(([, commit]) => commit !== "");
  return new URLSearchParams(chosen).toString();
}

interface CommitSelectProps {
  label: string;
  /** What no commit means. */
  first: string;
  value: string;
  proposal: Proposal;
  onChange: (commit: string) => void;
}

function CommitSelect(props: CommitSelectProps) {
  const options = createProjection<SelectOption[]>(
    () => [
      { value: "", label: props.first },
      ...props.proposal.commits.map(({ hash, subject, isReplaced }) => ({
        value: hash,
        label: `${hash.slice(0, 7)} ${subject}${isReplaced ? " (replaced)" : ""}`,
      })),
    ],
    [],
    { key: "value" },
  );
  return (
    <Select label={props.label} value={props.value} options={options} onChange={props.onChange} />
  );
}
