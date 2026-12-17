import { createSignal, For, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { IssueSummary, ItemList, ItemRef } from "../api/types.ts";
import { StateLabel } from "../components/StateLabel.tsx";
import { SearchField } from "../ui";
import { findIssues } from "./findIssues.ts";

interface IssuePickerProps {
  excluded: readonly number[];
  isBusy?: boolean;
  onPick: (issue: ItemRef) => void;
}

/** Finds an issue by its number or title. */
export function IssuePicker(props: IssuePickerProps) {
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
              <button type="button" disabled={props.isBusy} onClick={() => props.onPick(issue())}>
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
