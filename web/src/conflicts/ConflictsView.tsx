import { useNavigate } from "@solidjs/router";
import { createMemo, createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { ConflictResolution, Conflicts, FileDiff, Proposal } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { DiffView } from "../diff/DiffView.tsx";
import { formatCount } from "../format.ts";
import { itemHref } from "../paths.ts";
import { createTask } from "../item/createTask.ts";
import { useItem } from "../item/ItemContext.ts";
import { Button, Skeleton } from "../ui";
import { ConflictFileView } from "./ConflictFileView.tsx";
import { resolveAll, resolveFile, type Choice, type Choices } from "./resolution.ts";

export function ConflictsView(props: { proposal: Proposal }) {
  const isActive = () => props.proposal.state === "draft" || props.proposal.state === "open";
  return (
    <Show
      when={isActive() && props.proposal.branch}
      fallback={<p class="muted">There is nothing to merge.</p>}
    >
      {(branch) => (
        <Loading fallback={<Skeleton height="16rem" />}>
          <Resolver proposal={props.proposal} branch={branch()} />
        </Loading>
      )}
    </Show>
  );
}

function Resolver(props: { proposal: Proposal; branch: string }) {
  const session = useItem();
  const navigate = useNavigate();
  const commit = createTask();
  const api = () => `/api/proposals/${props.proposal.id}/conflicts`;
  const conflicts = createRemote<Conflicts>(api);
  // New commits on either side start the choices over.
  const [choices, setChoices] = createSignal<Choices>(() => {
    conflicts();
    return {};
  });
  const choose = (key: string, choice: Choice | null) =>
    setChoices((current) => {
      const { [key]: _, ...others } = current;
      return choice === null ? others : { ...others, [key]: choice };
    });

  const left = () =>
    conflicts().files.filter((file) => resolveFile(file, choices()) === null).length;
  const resolution = createMemo<ConflictResolution | null>(() => {
    const { headCommit, baseCommit, files } = conflicts();
    const resolved = resolveAll(files, choices());
    return resolved && { headCommit, baseCommit, files: resolved };
  });
  const preview = createMemo(async () => {
    const body = resolution();
    return body && (await sendJson<{ files: FileDiff[] }>("POST", `${api()}/preview`, body));
  });

  const commitMerge = () =>
    commit.run(async () => {
      await sendJson("POST", `${api()}/resolution`, resolution());
      session.reload();
      navigate(itemHref(props.proposal.id));
    });

  return (
    <Show
      when={conflicts().files.length > 0}
      fallback={<p>No conflicts with {props.proposal.baseBranch}.</p>}
    >
      <p>
        {formatCount(conflicts().files.length, "file")} of <code>{props.branch}</code> in conflict
        with <code>{props.proposal.baseBranch}</code>. Choose what to keep here, or let an agent
        merge them.
      </p>
      <CopyRequest
        text={requestText(
          props.proposal,
          props.branch,
          conflicts().files.map((file) => file.path),
        )}
      />
      <For each={conflicts().files} keyed={(file) => file.path}>
        {(file) => (
          <ConflictFileView
            file={file()}
            branch={props.branch}
            baseBranch={props.proposal.baseBranch}
            choices={choices()}
            onChoose={choose}
          />
        )}
      </For>
      <section class="panel">
        <Show
          when={resolution()}
          fallback={<p class="muted">{formatCount(left(), "file")} left to resolve</p>}
        >
          <h2>Changes to {props.branch}</h2>
          <Loading fallback={<Skeleton height="8rem" />}>
            <Show when={preview()}>{(result) => <DiffView files={result().files} />}</Show>
          </Loading>
        </Show>
        <ErrorText message={commit.error()} />
        <div class="panel-buttons">
          <Button
            variant="primary"
            disabled={resolution() === null}
            loading={commit.isBusy()}
            onClick={() => void commitMerge()}
          >
            Commit merge
          </Button>
        </div>
      </section>
    </Show>
  );
}

function CopyRequest(props: { text: string }) {
  const copy = createTask();
  const [isCopied, setIsCopied] = createSignal(false);
  return (
    <>
      <Button
        size="sm"
        onClick={async () =>
          setIsCopied(await copy.run(() => navigator.clipboard.writeText(props.text)))
        }
      >
        {isCopied() ? "Copied" : "Copy a request for an agent"}
      </Button>
      <ErrorText message={copy.error()} />
    </>
  );
}

function requestText(proposal: Proposal, branch: string, paths: readonly string[]): string {
  return `Run \`lh pr update ${proposal.id}\` in the worktree of \`${branch}\`. It merges \`${proposal.baseBranch}\` into the branch and leaves conflict markers in these files:

${paths.map((path) => `- ${path}`).join("\n")}

Resolve them so that the changes of both sides still work, run the tests, and commit the merge.
`;
}
