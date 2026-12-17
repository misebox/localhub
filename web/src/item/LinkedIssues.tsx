import { createSignal, For, Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { IssueSummary, ItemList, ItemRef } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { StateLabel } from "../components/StateLabel.tsx";
import { Button, SearchField } from "../ui";
import { createTask } from "./createTask.ts";
import { findIssues } from "./findIssues.ts";
import { useItem } from "./ItemContext.ts";
import { ItemRefs, Section } from "./SideParts.tsx";

interface LinkedIssuesProps {
  title: string;
  issues: readonly ItemRef[];
  /** Where the links are in the API of the item. */
  path: "dependencies" | "related" | "issues";
}

/** Issues linked to the item. Each added or removed one is saved at once. */
export function LinkedIssues(props: LinkedIssuesProps) {
  const session = useItem();
  const [isEditing, setIsEditing] = createSignal(false);
  const change = createTask();
  const send = (method: "PUT" | "DELETE", id: number) =>
    change.run(() => session.send(method, `/${props.path}/${id}`));

  return (
    <Section
      title={props.title}
      isShown={props.issues.length > 0 || !session.item.isDeleted}
      action={
        <Show when={!session.item.isDeleted}>
          <Button
            size="sm"
            variant="ghost"
            aria-label={`${isEditing() ? "Finish editing" : "Edit"} ${props.title}`}
            onClick={() => setIsEditing(!isEditing())}
          >
            {isEditing() ? "Done" : "Edit"}
          </Button>
        </Show>
      }
    >
      <Show when={props.issues.length > 0} fallback={<p class="muted">None</p>}>
        <ItemRefs
          items={props.issues}
          action={(issue) => (
            <Show when={isEditing()}>
              <Button
                size="sm"
                variant="ghost"
                aria-label={`Remove #${issue.id}`}
                disabled={change.isBusy()}
                onClick={() => void send("DELETE", issue.id)}
              >
                Remove
              </Button>
            </Show>
          )}
        />
      </Show>
      <Show when={isEditing()}>
        <Loading fallback={<p class="muted">Loading issues</p>}>
          <IssuePicker
            excluded={[session.item.id, ...props.issues.map(({ id }) => id)]}
            isBusy={change.isBusy()}
            onPick={(id) => void send("PUT", id)}
          />
        </Loading>
      </Show>
      <ErrorText message={change.error()} />
    </Section>
  );
}

interface IssuePickerProps {
  excluded: readonly number[];
  isBusy: boolean;
  onPick: (id: number) => void;
}

function IssuePicker(props: IssuePickerProps) {
  const issues = createRemote<ItemList<IssueSummary>>(() => "/api/items?kind=issue&perPage=all");
  const [query, setQuery] = createSignal("");
  const found = () => findIssues(issues().items, query(), props.excluded);
  return (
    <div class="issue-picker">
      <SearchField
        size="sm"
        aria-label="Find an issue to add"
        placeholder="Add by number or title"
        value={query()}
        onInput={setQuery}
      />
      <ul>
        <For each={found()} keyed={(issue: IssueSummary) => issue.id}>
          {(issue) => (
            <li>
              <button
                type="button"
                disabled={props.isBusy}
                onClick={() => props.onPick(issue().id)}
              >
                #{issue().id} {issue().title}
                <StateLabel state={issue().state} />
              </button>
            </li>
          )}
        </For>
      </ul>
      <Show when={found().length === 0}>
        <p class="muted">No issue found</p>
      </Show>
    </div>
  );
}
