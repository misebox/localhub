import { createSignal, Match, Show, Switch } from "solid-js";
import { sendJson } from "../api/client.ts";
import type { BranchUpdate, Proposal } from "../api/types.ts";
import { CommitLink } from "../components/CommitLink.tsx";
import { ErrorText } from "../components/ErrorText.tsx";
import { itemHref } from "../paths.ts";
import { Button } from "../ui";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";

/** Merges the base branch into the branch, as `lh pr update`, and says what happened. */
export function UpdateBranch(props: { proposal: Proposal }) {
  const session = useItem();
  const task = createTask();
  const [result, setResult] = createSignal<BranchUpdate | null>(null);
  const canUpdate = () =>
    props.proposal.isBehindBase && props.proposal.mergeability.status !== "conflicting";

  const update = () =>
    void task.run(async () => {
      setResult(null);
      const { id, headCommit: commit } = props.proposal;
      setResult(await sendJson<BranchUpdate>("POST", `/api/proposals/${id}/update`, { commit }));
      session.reload();
    });

  return (
    <>
      <Show when={canUpdate()}>
        <p class="update-branch">
          <span>
            {props.proposal.baseBranch} has commits that <code>{props.proposal.branch}</code> does
            not.
          </span>
          <Button size="sm" loading={task.isBusy()} onClick={update}>
            Update branch
          </Button>
        </p>
      </Show>
      <ErrorText message={task.error()} />
      <Show when={result()}>
        {(done) => (
          <p>
            <Switch>
              <Match when={done().outcome === "merged" && done().commit}>
                {(commit) => (
                  <>
                    Merged {props.proposal.baseBranch} into the branch as{" "}
                    <CommitLink hash={commit()} />
                  </>
                )}
              </Match>
              <Match when={done().outcome === "up_to_date"}>
                The branch has every commit of {props.proposal.baseBranch}
              </Match>
              <Match when={done().outcome === "conflicts"}>
                Nothing changed: the branch conflicts with {props.proposal.baseBranch} in{" "}
                {done().paths.join(", ")}.{" "}
                <a href={itemHref("proposal", props.proposal.id, "/conflicts")}>
                  Resolve conflicts
                </a>
              </Match>
            </Switch>
          </p>
        )}
      </Show>
    </>
  );
}
