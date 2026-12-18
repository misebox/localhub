import type { JSX } from "@solidjs/web";
import { createEffect } from "solid-js";
import { setPageName } from "../title.ts";

/** The heading, and the page's part of the browser tab's title. `children` replace the text in the heading. */
export function PageTitle(props: { text: string; children?: JSX.Element }) {
  createEffect(() => props.text, setPageName);
  return <h1>{props.children ?? props.text}</h1>;
}
