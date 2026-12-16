/** A state as a glyph and a color, so it reads without the color too. */
export function StateLabel(props: { state: string }) {
  return (
    <span class={["label", `s-${props.state.replaceAll("_", "-")}`]}>
      {props.state.replaceAll("_", " ")}
    </span>
  );
}
