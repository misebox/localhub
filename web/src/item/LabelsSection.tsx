import type { Label } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { sameName } from "./findLabels.ts";
import { LabelEditor } from "./LabelEditor.tsx";

/** The labels of the issue. Each added or removed one is saved at once. */
export function LabelsSection(props: { labels: readonly Label[] }) {
  const session = useItem();
  const change = createTask();
  const save = (names: string[]) =>
    void change.run(() => session.send("PUT", "/labels", { labels: names }));
  const names = () => props.labels.map((label) => label.name);
  return (
    <>
      <LabelEditor
        labels={props.labels}
        isBusy={change.isBusy()}
        isReadOnly={session.item.isDeleted}
        onAdd={(name) => save([...names(), name])}
        onRemove={(name) => save(names().filter((other) => !sameName(other, name)))}
      />
      <ErrorText message={change.error()} />
    </>
  );
}
