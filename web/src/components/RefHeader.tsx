import { Errored, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { Command } from "../api/types.ts";
import { ShortcutButtons } from "../commands/RunControls.tsx";
import { commitsHref, treeHref } from "../paths.ts";
import { PageTitle } from "./PageTitle.tsx";
import { Tabs } from "./Tabs.tsx";

/** The title and the tabs of a branch, or of a commit by its hash. */
export function RefHeader(props: { branch: string; tab: "Commits" | "Files" }) {
  const isCommit = () => /^[0-9a-f]{40}$/.test(props.branch);
  const name = () => (isCommit() ? props.branch.slice(0, 7) : props.branch);
  return (
    <>
      <div class="title-bar">
        <PageTitle text={name()} />
        <Show when={!isCommit()}>
          <Errored fallback={null}>
            <Loading>
              <Shortcuts branch={props.branch} />
            </Loading>
          </Errored>
        </Show>
      </div>
      <Tabs
        label="Branch"
        tabs={[
          { label: "Commits", href: commitsHref(props.branch), isCurrent: props.tab === "Commits" },
          { label: "Files", href: treeHref(props.branch), isCurrent: props.tab === "Files" },
        ]}
      />
    </>
  );
}

function Shortcuts(props: { branch: string }) {
  const list = createRemote<{ commands: Command[] }>(() => "/api/commands");
  return <ShortcutButtons commands={list().commands} branch={props.branch} />;
}
