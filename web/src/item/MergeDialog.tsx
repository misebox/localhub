import { createSignal, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { MergeOptions, Proposal } from "../api/types.ts";
import { Checkbox } from "../ui";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { useItem } from "./ItemContext.ts";
import { canSquash, countUnresolved } from "./proposal.ts";

interface MergeDialogProps {
  open: boolean;
  proposal: Proposal;
  onMerged: (keptBranchReason: string | null) => void;
  onClose: () => void;
}

export function MergeDialog(props: MergeDialogProps) {
  const session = useItem();
  const [squash, setSquash] = createSignal(false);
  const [keepOpen, setKeepOpen] = createSignal(false);
  const [deleteBranch, setDeleteBranch] = createSignal(
    () => session.repository.settings.deleteBranchOnMerge,
  );

  async function merge(): Promise<void> {
    const { id, headCommit: commit } = props.proposal;
    const options: MergeOptions = {
      squash: canSquash(props.proposal) && squash(),
      keepOpen: keepOpen(),
      deleteBranch: deleteBranch(),
    };
    const { keptBranchReason } = await sendJson<{ keptBranchReason: string | null }>(
      "POST",
      `/api/proposals/${id}/merge`,
      { commit, ...options },
    );
    session.reload();
    props.onMerged(keptBranchReason);
  }

  return (
    <ConfirmDialog
      open={props.open}
      title={`Merge #${props.proposal.id} into ${props.proposal.baseBranch}?`}
      confirmLabel="Merge"
      onConfirm={merge}
      onClose={() => props.onClose()}
    >
      <Show when={countUnresolved(props.proposal) > 0}>
        <p class="warning-text">Some comments are unresolved.</p>
      </Show>
      <div class="options">
        <Show when={canSquash(props.proposal)}>
          <Checkbox label="Squash into one commit" checked={squash()} onChange={setSquash} />
        </Show>
        <Show when={props.proposal.issues.length > 0}>
          <Checkbox label="Keep the issues open" checked={keepOpen()} onChange={setKeepOpen} />
        </Show>
        <Checkbox label="Delete the branch" checked={deleteBranch()} onChange={setDeleteBranch} />
      </div>
    </ConfirmDialog>
  );
}
