import type { JSX } from "@solidjs/web";
import { createEffect } from "solid-js";

/** The heading, and the browser tab's title. `children` replace the text in the heading. */
export function PageTitle(props: { text: string; children?: JSX.Element }) {
  createEffect(
    () => props.text,
    (text) => {
      document.title = `${text} · LocalHub`;
    },
  );
  return <h1>{props.children ?? props.text}</h1>;
}
