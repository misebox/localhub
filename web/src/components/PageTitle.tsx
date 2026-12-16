import { createEffect } from "solid-js";

export function PageTitle(props: { text: string }) {
  createEffect(
    () => props.text,
    (text) => {
      document.title = `${text} · LocalHub`;
    },
  );
  return <h1>{props.text}</h1>;
}
