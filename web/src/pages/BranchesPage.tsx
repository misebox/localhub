import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, Command, ItemRef } from "../api/types.ts";
import { itemHref } from "../paths.ts";
import { RunOnBranch } from "../commands/RunControls.tsx";
import { Age } from "../components/Age.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { CommitLink } from "../components/CommitLink.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { ItemStateLabel } from "../components/StateLabel.tsx";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { Button, EmptyState, Skeleton, Table, type Column } from "../ui";

export function BranchesPage() {
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  const commands = createRemote<{ commands: Command[] }>(() => "/api/commands");
  const [deleting, setDeleting] = createSignal<string | null>(null);

  const columns = (): Column<Branch>[] => [
    {
      key: "name",
      header: "Branch",
      render: (_, branch) => (
        <span class="row-actions">
          <BranchLink branch={branch.name} />
          <Show when={branch.isBase}>
            <span class="tag">base</span>
          </Show>
        </span>
      ),
    },
    {
      key: "lastCommit",
      header: "Last commit",
      render: (_, { lastCommit }) => (
        <span>
          <CommitLink hash={lastCommit.hash} /> {lastCommit.subject}{" "}
          <span class="muted">
            <Age at={lastCommit.committedAt} />
          </span>
        </span>
      ),
    },
    {
      key: "proposals",
      header: "Proposals",
      render: (_, branch) => <Refs items={branch.proposals} />,
    },
    { key: "issues", header: "Issues", render: (_, branch) => <Refs items={branch.issues} /> },
    {
      key: "actions",
      header: "",
      nowrap: true,
      sticky: "end",
      render: (_, branch) => (
        <span class="row-actions">
          <RunOnBranch branch={branch.name} commands={commands().commands} />
          <Button
            size="sm"
            variant="danger"
            disabled={branch.deleteBlocker !== null}
            title={
              branch.deleteBlocker === null ? "Delete the branch" : `Kept: ${branch.deleteBlocker}`
            }
            onClick={() => setDeleting(branch.name)}
          >
            Delete
          </Button>
        </span>
      ),
    },
  ];

  return (
    <>
      <PageTitle text="Branches" />
      <p class="muted">
        A branch can be deleted once it is merged: its proposal was merged at its last commit, or
        the base branch has all its commits and its issue is closed.
      </p>
      <Loading fallback={<Skeleton height="16rem" />}>
        <Show when={list().branches.length > 0} fallback={<EmptyState title="No branches" />}>
          <Table aria-label="Branches" columns={columns()} data={list().branches} />
        </Show>
      </Loading>
      <ConfirmDialog
        open={deleting() !== null}
        title={`Delete ${deleting() ?? ""}?`}
        confirmLabel="Delete branch"
        variant="danger"
        onConfirm={async () => {
          const name = deleting() ?? "";
          await sendJson("DELETE", `/api/branches?name=${encodeURIComponent(name)}`);
        }}
        onClose={() => setDeleting(null)}
      >
        <p>Its worktree under .localhub/worktrees/ goes too, if lh made it.</p>
      </ConfirmDialog>
    </>
  );
}

function Refs(props: { items: readonly ItemRef[] }) {
  return (
    <span class="ref-list">
      <For each={props.items}>
        {(item) => (
          <a href={itemHref(item.id)} title={item.title}>
            #{item.id} <ItemStateLabel state={item.state} mark={item.mark} />
          </a>
        )}
      </For>
    </span>
  );
}
