import { createSignal, For, Loading, Show } from "solid-js";
import { sendJson } from "../api/client.ts";
import { createRemote } from "../api/createRemote.ts";
import type { Branch, Command, ItemKind, ItemRef } from "../api/types.ts";
import { itemHref } from "../paths.ts";
import { RunOnBranch } from "../commands/RunControls.tsx";
import { Age } from "../components/Age.tsx";
import { BranchLink } from "../components/BranchLink.tsx";
import { CommitLink } from "../components/CommitLink.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { PageTitle } from "../components/PageTitle.tsx";
import { ItemStateLabel } from "../components/StateLabel.tsx";
import { ConfirmDialog } from "../item/ConfirmDialog.tsx";
import { createTask } from "../item/createTask.ts";
import {
  Button,
  Dialog,
  DialogBody,
  DialogFooter,
  DialogHeader,
  EmptyState,
  Select,
  Skeleton,
  Table,
  TextField,
  type Column,
} from "../ui";

export function BranchesPage() {
  const list = createRemote<{ branches: Branch[] }>(() => "/api/branches");
  const commands = createRemote<{ commands: Command[] }>(() => "/api/commands");
  const [deleting, setDeleting] = createSignal<string | null>(null);
  const [isAdding, setIsAdding] = createSignal(false);

  const columns = (): Column<Branch>[] => [
    {
      key: "name",
      header: "Branch",
      width: "15rem",
      render: (_, branch) => (
        <span class="branch-name">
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
      render: (_, branch) => <Refs kind="proposal" items={branch.proposals} />,
    },
    {
      key: "issues",
      header: "Issues",
      render: (_, branch) => <Refs kind="issue" items={branch.issues} />,
    },
    {
      key: "run",
      header: "Run",
      nowrap: true,
      render: (_, branch) => (
        <span class="row-actions">
          <RunOnBranch branch={branch.name} commands={commands().commands} />
        </span>
      ),
    },
    {
      key: "delete",
      header: "",
      nowrap: true,
      sticky: "end",
      render: (_, branch) => (
        <Button
          size="sm"
          variant="ghost"
          class="delete-branch"
          disabled={branch.deleteBlocker !== null}
          title={
            branch.deleteBlocker === null ? "Delete the branch" : `Kept: ${branch.deleteBlocker}`
          }
          aria-label={`Delete ${branch.name}`}
          onClick={() => setDeleting(branch.name)}
        >
          Delete
        </Button>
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
      <p>
        <Button variant="primary" onClick={() => setIsAdding(true)}>
          Add branch
        </Button>
      </p>
      <Loading fallback={<Skeleton height="16rem" />}>
        <AddBranchDialog
          open={isAdding()}
          branches={list().branches}
          onClose={() => setIsAdding(false)}
        />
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

interface AddBranchProps {
  open: boolean;
  branches: readonly Branch[];
  onClose: () => void;
}

function AddBranchDialog(props: AddBranchProps) {
  return (
    <Dialog open={props.open} onClose={() => props.onClose()} size="sm">
      <Show when={props.open}>
        <AddBranchForm {...props} />
      </Show>
    </Dialog>
  );
}

/** Makes the branch at the newest commit of another, the base branch at first. Nothing switches to it. */
function AddBranchForm(props: AddBranchProps) {
  const task = createTask();
  const [name, setName] = createSignal("");
  const base = props.branches.find((branch) => branch.isBase) ?? props.branches[0];
  const [from, setFrom] = createSignal(base?.name ?? "");
  const isEmpty = () => name().trim() === "";

  async function add(): Promise<void> {
    if (isEmpty()) return;
    const body = { name: name().trim(), from: from() };
    if (await task.run(() => sendJson("POST", "/api/branches", body))) props.onClose();
  }

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        void add();
      }}
    >
      <DialogHeader>Add a branch</DialogHeader>
      <DialogBody class="pattern-form">
        <TextField label="Name" placeholder="feature/name" value={name()} onInput={setName} />
        <Select
          label="Start from"
          hint="The new branch starts at its newest commit"
          value={from()}
          options={props.branches.map((branch) => ({ value: branch.name, label: branch.name }))}
          onChange={setFrom}
        />
        <ErrorText message={task.error()} />
      </DialogBody>
      <DialogFooter>
        <Button onClick={() => props.onClose()}>Cancel</Button>
        <Button type="submit" variant="primary" disabled={isEmpty()} loading={task.isBusy()}>
          Add branch
        </Button>
      </DialogFooter>
    </form>
  );
}

function Refs(props: { kind: ItemKind; items: readonly ItemRef[] }) {
  return (
    <span class="ref-list">
      <For each={props.items}>
        {(item) => (
          <a href={itemHref(props.kind, item.id)} title={item.title}>
            #{item.id} <ItemStateLabel state={item.state} mark={item.mark} />
          </a>
        )}
      </For>
    </span>
  );
}
