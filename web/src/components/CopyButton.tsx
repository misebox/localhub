import { createSignal, onCleanup } from "solid-js";
import { Button, cls } from "../ui";

/** How long "Copied" stays. */
const SHOWN_MS = 1500;

interface CopyButtonProps {
  /** The text to copy, read when it is pressed. */
  text: () => string;
  /** What it copies, such as "the comment". */
  label: string;
  class?: string;
}

export function CopyButton(props: CopyButtonProps) {
  const [result, setResult] = createSignal<string | null>(null);
  let timer: ReturnType<typeof setTimeout> | undefined;
  onCleanup(() => clearTimeout(timer));

  async function copy(): Promise<void> {
    const isDone = await navigator.clipboard.writeText(props.text()).then(
      () => true,
      () => false,
    );
    setResult(isDone ? "Copied" : "Not copied");
    clearTimeout(timer);
    timer = setTimeout(() => setResult(null), SHOWN_MS);
  }

  return (
    <Button
      size="sm"
      variant="ghost"
      class={cls("copy-button", props.class)}
      aria-label={result() ?? `Copy ${props.label}`}
      aria-live="polite"
      onClick={() => void copy()}
    >
      {result() ?? "Copy"}
    </Button>
  );
}
