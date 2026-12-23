import { sendJson } from "../api/client.ts";
import type { Proposal } from "../api/types.ts";
import { ConfirmDialog } from "./ConfirmDialog.tsx";
import { useItem } from "./ItemContext.ts";

interface PublishDialogProps {
  open: boolean;
  proposal: Proposal;
  onClose: () => void;
}

export function PublishDialog(props: PublishDialogProps) {
  const session = useItem();

  async function publish(): Promise<void> {
    const { id, headCommit: commit } = props.proposal;
    await sendJson("POST", `/api/proposals/${id}/publish`, { commit });
    session.reload();
  }

  return (
    <ConfirmDialog
      open={props.open}
      title={`Publish #${props.proposal.id} as a pull request?`}
      confirmLabel="Publish"
      onConfirm={publish}
      onClose={() => props.onClose()}
    >
      <p>
        lh runs <code>gh pr create</code> with your GitHub login:
      </p>
      <p>
        <code>{props.proposal.baseBranch}</code> ← <code>{props.proposal.branch}</code>
        <br />
        {props.proposal.title}
      </p>
      <p class="muted">
        Push the branch first. Only the text is sent, not the attachments. The proposal is then
        merged on GitHub.
      </p>
    </ConfirmDialog>
  );
}
