import { For } from "solid-js";
import { type AnsiStyle, parseAnsi } from "./ansi.ts";

function cssOf(style: AnsiStyle): string {
  return [
    style.color && `color: ${style.color}`,
    style.background && `background: ${style.background}`,
    style.isBold && "font-weight: 700",
    style.isDim && "opacity: 0.7",
    style.isItalic && "font-style: italic",
    style.isUnderlined && "text-decoration: underline",
  ]
    .filter(Boolean)
    .join("; ");
}

/** Terminal output in its colors. */
export function AnsiText(props: { text: string }) {
  return (
    <For each={parseAnsi(props.text)} keyed={false}>
      {(segment) => {
        const css = () => cssOf(segment().style);
        return css() === "" ? segment().text : <span style={css()}>{segment().text}</span>;
      }}
    </For>
  );
}
