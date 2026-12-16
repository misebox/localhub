import { Show } from "solid-js";

export function ErrorText(props: { message: string | null }) {
  return (
    <Show when={props.message}>
      <p class="error-text" role="alert">
        {props.message}
      </p>
    </Show>
  );
}
