import { useLocation, useNavigate } from "@solidjs/router";
import { createMemo, createProjection, createSignal, For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Proposal, ProposalDiff } from "../api/types.ts";
import { DiffView, type LinePlace } from "../diff/DiffView.tsx";
import { Select, Skeleton, type SelectOption } from "../ui";
import { Composer } from "./Composer.tsx";
import { useItem } from "./ItemContext.ts";
import { ProposalPanel } from "./ProposalPanel.tsx";
import { ThreadView } from "./ThreadView.tsx";
import { listThreads } from "./timeline.ts";

/** The changes of a proposal. Those of the newest commit take comments. */
export function ProposalFiles(props: { proposal: Proposal }) {
  return (
    <Show
      when={props.proposal.headCommit !== null}
      fallback={<p class="muted">There are no commits yet.</p>}
    >
      <ProposalChanges proposal={props.proposal} />
      <ProposalPanel proposal={props.proposal} />
    </Show>
  );
}

function ProposalChanges(props: { proposal: Proposal }) {
  const session = useItem();
  const location = useLocation();
  const navigate = useNavigate();
  const [writingAt, setWritingAt] = createSignal<LinePlace | null>(null);

  const range = createMemo(() => {
    const params = new URLSearchParams(location.search);
    return { from: params.get("from") ?? "", to: params.get("to") ?? "" };
  });
  const show = (change: Partial<CommitRange>) => {
    setWritingAt(null);
    navigate(`${location.pathname}?${toSearch({ ...range(), ...change })}`, { scroll: false });
  };
  const diff = createRemote<ProposalDiff>(
    () => `/api/proposals/${props.proposal.id}/diff?${toSearch(range())}`,
  );
  const takesComments = () => !props.proposal.isDeleted && diff().to === props.proposal.headCommit;

  const threads = createMemo(() => listThreads(props.proposal));
  const threadsAt = ({ path, line }: LinePlace) =>
    diff().to === props.proposal.headCommit
      ? threads().filter(
          ({ root }) => root.position?.currentPath === path && root.position.currentLine === line,
        )
      : [];
  const isWritingAt = ({ path, line }: LinePlace) =>
    writingAt()?.path === path && writingAt()?.line === line;

  return (
    <>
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
        <DiffView
          files={diff().files}
          commit={diff().to}
          onPickLine={takesComments() ? setWritingAt : undefined}
          below={(place) => (
            <Show when={threadsAt(place).length > 0 || isWritingAt(place)}>
              <tr class="line-notes">
                <td colspan="3">
                  <For each={threadsAt(place)} keyed={(thread) => thread.root.number}>
                    {(thread) => (
                      <ThreadView
                        thread={thread()}
                        target={null}
                        showsCode={false}
                        onResolved={() => {}}
                      />
                    )}
                  </For>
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
          )}
        />
      </Loading>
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
