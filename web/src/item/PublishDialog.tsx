import { createSignal, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Proposal, PublishOptions, RemoteBranches } from "../api/types.ts";
import { Checkbox, Select } from "../ui";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { useItem } from "./ItemContext.ts";
import { defaultRemoteBase, draftOnlyReason } from "./proposal.ts";

interface PublishDialogProps {
  open: boolean;
  proposal: Proposal;
  onClose: () => void;
}

/** Reads the remote branches only while it is open. */
export function PublishDialog(props: PublishDialogProps) {
  return (
    <Show when={props.open}>
      <Loading>
        <PublishForm proposal={props.proposal} onClose={props.onClose} />
      </Loading>
    </Show>
  );
}

function PublishForm(props: { proposal: Proposal; onClose: () => void }) {
  const session = useItem();
  const remote = createRemote<RemoteBranches>(
    () => `/api/proposals/${props.proposal.id}/remote-branches`,
  );
  const [picked, setPicked] = createSignal<string | null>(null);
  const [isDraft, setIsDraft] = createSignal(false);
  const draftOnly = () => draftOnlyReason(props.proposal);
  const draftHint = () => {
    const reason = draftOnly();
    return reason === null ? undefined : `${reason}: only a draft pull request can be made.`;
  };
  const hasBranches = () => remote().branches.length > 0;
  /** "" until one is chosen; the proposal's base when the remote has no branches. */
  const base = () =>
    hasBranches()
      ? (picked() ?? defaultRemoteBase(props.proposal, remote().branches))
      : props.proposal.baseBranch;

  async function publish(): Promise<void> {
    const options: PublishOptions = {
      commit: props.proposal.headCommit,
      base: hasBranches() ? base() : null,
      isDraft: draftOnly() !== null || isDraft(),
    };
    await sendJson("POST", `/api/proposals/${props.proposal.id}/publish`, options);
    session.reload();
  }

  return (
    <ConfirmDialog
      open
      title={`Publish #${props.proposal.id} as a pull request?`}
      confirmLabel="Publish"
      isDisabled={base() === ""}
      onConfirm={publish}
      onClose={() => props.onClose()}
    >
      <p>
        lh runs <code>gh pr create</code> with your GitHub login:
      </p>
      <Show
        when={hasBranches()}
        fallback={
          <p class="muted">
            No remote branches found: the pull request merges into{" "}
            <code>{props.proposal.baseBranch}</code>.
          </p>
        }
      >
        <Select
          label={`Base branch on ${remote().remote ?? "the remote"}`}
          value={base()}
          options={[
            ...(base() === "" ? [{ value: "", label: "Choose a branch" }] : []),
            ...remote().branches.map((name) => ({ value: name, label: name })),
          ]}
          onChange={setPicked}
        />
      </Show>
      <p>
        <code>{base() || "?"}</code> ← <code>{props.proposal.branch}</code>
        <br />
        {props.proposal.title}
      </p>
      <div class="options">
        <Checkbox
          label="Draft pull request"
          checked={draftOnly() !== null || isDraft()}
          disabled={draftOnly() !== null}
          hint={draftHint()}
          onChange={setIsDraft}
        />
      </div>
      <p class="muted">
        Push the branch first. Only the text is sent, not the attachments. The proposal is then
        merged on GitHub.
      </p>
    </ConfirmDialog>
  );
}
