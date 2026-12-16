import { createEffect, createSignal, For, Show } from "solid-js";
import type { Reaction, ReactionKind } from "../api/types.ts";
import { ErrorText } from "../components/ErrorText.tsx";
import { createTask } from "./createTask.ts";
import { useItem } from "./ItemContext.ts";
import { hasReacted, REACTIONS } from "./reactions.ts";

interface ReactionBarProps {
  reactions: readonly Reaction[];
  /** What they are on: "" for the item, or "/comments/<number>". */
  path: string;
}

/** An icon that opens the choices, and the reactions made so far with their authors. */
export function ReactionBar(props: ReactionBarProps) {
  const { item, send, isOwn } = useItem();
  const change = createTask();
  const [isPicking, setIsPicking] = createSignal(false);
  const isOn = (kind: ReactionKind) => hasReacted(props.reactions, kind, isOwn);

  let picker: HTMLElement | undefined;
  const closeFromOutside = ({ target }: PointerEvent): void => {
    if (!(target instanceof Node && picker?.contains(target))) setIsPicking(false);
  };
  const closeOnEscape = ({ key }: KeyboardEvent): void => {
    if (key === "Escape") setIsPicking(false);
  };
  createEffect(isPicking, (isOpen) => {
    if (!isOpen) return undefined;
    document.addEventListener("pointerdown", closeFromOutside);
    document.addEventListener("keydown", closeOnEscape);
    return () => {
      document.removeEventListener("pointerdown", closeFromOutside);
      document.removeEventListener("keydown", closeOnEscape);
    };
  });

  async function toggle(kind: ReactionKind): Promise<void> {
    const method = isOn(kind) ? "DELETE" : "PUT";
    if (await change.run(() => send(method, `${props.path}/reactions/${kind}`))) {
      setIsPicking(false);
    }
  }

  return (
    <div class="reaction-bar">
      <div class="reactions">
        <Show when={!item.isDeleted}>
          <span class="reaction-picker" ref={(element) => (picker = element)}>
            <button
              type="button"
              class="reaction-icon"
              aria-label="Reactions"
              aria-expanded={isPicking() ? "true" : "false"}
              onClick={() => setIsPicking((open) => !open)}
            >
              <FaceIcon />
            </button>
            <Show when={isPicking()}>
              <span class="reaction-choices">
                <For each={REACTIONS}>
                  {({ kind }) => (
                    <ReactionButton
                      kind={kind}
                      isOn={isOn(kind)}
                      onClick={() => void toggle(kind)}
                    />
                  )}
                </For>
              </span>
            </Show>
          </span>
        </Show>
        <For each={props.reactions}>
          {(reaction) => (
            <ReactionButton
              kind={reaction.kind}
              names={reaction.authors.map((author) => author.name).join(", ")}
              isOn={isOn(reaction.kind)}
              disabled={item.isDeleted}
              onClick={() => void toggle(reaction.kind)}
            />
          )}
        </For>
      </div>
      <ErrorText message={change.error()} />
    </div>
  );
}

interface ReactionButtonProps {
  kind: ReactionKind;
  names?: string;
  isOn: boolean;
  disabled?: boolean;
  onClick: () => void;
}

function ReactionButton(props: ReactionButtonProps) {
  const reaction = () => REACTIONS.find(({ kind }) => kind === props.kind);
  return (
    <button
      type="button"
      class="reaction"
      data-label={reaction()?.label}
      aria-label={[reaction()?.label, props.names].filter(Boolean).join(": ")}
      aria-pressed={props.isOn ? "true" : "false"}
      disabled={props.disabled}
      onClick={() => props.onClick()}
    >
      {reaction()?.emoji} {props.names}
    </button>
  );
}

function FaceIcon() {
  return (
    <svg
      viewBox="0 0 20 20"
      width="18"
      height="18"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      aria-hidden="true"
    >
      <circle cx="10" cy="10" r="7.5" />
      <path d="M7 12c1.5 2 4.5 2 6 0M7.5 8v.01M12.5 8v.01" />
    </svg>
  );
}
