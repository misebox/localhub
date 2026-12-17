import { For } from "solid-js";
import { Button } from "../ui";
import type { ListView } from "./listQuery.ts";

const VIEWS: readonly { view: ListView; label: string; icon: string }[] = [
  { view: "list", label: "List", icon: "M2 4h12M2 8h12M2 12h12" },
  { view: "tree", label: "Dependency tree", icon: "M2 3h6M4 3v10h4M4 8h4M10 8h4M10 13h4" },
];

export function ViewToggle(props: { view: ListView; onChange: (view: ListView) => void }) {
  return (
    <div class="view-toggle" role="group" aria-label="View">
      <For each={VIEWS}>
        {({ view, label, icon }) => (
          <Button
            variant="ghost"
            aria-label={label}
            title={label}
            aria-pressed={props.view === view ? "true" : "false"}
            onClick={() => props.onChange(view)}
          >
            <svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true">
              <path d={icon} fill="none" stroke="currentColor" stroke-width="1.6" />
            </svg>
          </Button>
        )}
      </For>
    </div>
  );
}
