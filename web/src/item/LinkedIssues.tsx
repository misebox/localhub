import { createSignal, Loading, Show } from "solid-js";
import type { ItemRef } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { Button } from "../ui";
import { createTask } from "./createTask.ts";
import { IssuePicker } from "./IssuePicker.tsx";
import { useItem } from "./ItemContext.ts";
import { ItemRefs, Section } from "./SideParts.tsx";

interface LinkedIssuesProps {
  title: string;
  issues: readonly ItemRef[];
  /** Where the links are in the API of the item. */
  path: "dependencies" | "related" | "issues" | "parent" | "sub-issues";
}

/** Issues linked to the item. Each added or removed one is saved at once. */
export function LinkedIssues(props: LinkedIssuesProps) {
  const session = useItem();
  const change = createTask();
  const send = (method: "PUT" | "DELETE", id: number) =>
    change.run(() => session.send(method, `/${props.path}/${id}`));

  return (
    <Show when={props.issues.length > 0 || !session.item.isDeleted}>
      <IssueLinks
        title={props.title}
        issues={props.issues}
        excluded={[session.item.id]}
        isBusy={change.isBusy()}
        isReadOnly={session.item.isDeleted}
        onAdd={(issue) => void send("PUT", issue.id)}
        onRemove={(issue) => void send("DELETE", issue.id)}
      />
      <ErrorText message={change.error()} />
    </Show>
  );
}

interface IssueLinksProps {
  title: string;
  issues: readonly ItemRef[];
  /** Issues that cannot be added, besides those that are. */
  excluded?: readonly number[];
  isBusy?: boolean;
  isReadOnly?: boolean;
  /** Opens the issues in a tab, which keeps what is typed in the page. */
  opensTab?: boolean;
  onAdd: (issue: ItemRef) => void;
  onRemove: (issue: ItemRef) => void;
}

/** A list of issues with a button to add and remove some. */
export function IssueLinks(props: IssueLinksProps) {
  const [isEditing, setIsEditing] = createSignal(false);
  return (
    <Section
      title={props.title}
      isShown
      action={
        <Show when={!props.isReadOnly}>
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
          kind="issue"
          items={props.issues}
          opensTab={props.opensTab ?? false}
          action={(issue) => (
            <Show when={isEditing()}>
              <Button
                size="sm"
                variant="ghost"
                aria-label={`Remove #${issue.id}`}
                disabled={props.isBusy}
                onClick={() => props.onRemove(issue)}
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
            excluded={[...(props.excluded ?? []), ...props.issues.map(({ id }) => id)]}
            isBusy={props.isBusy ?? false}
            onPick={(issue) => props.onAdd(issue)}
          />
        </Loading>
      </Show>
    </Section>
  );
}
