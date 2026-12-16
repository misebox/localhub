import { For, Show } from "solid-js";
import type { CommentPosition } from "../api/types.ts";
import { blobHref } from "../paths.ts";

interface CodeExcerptProps {
  position: CommentPosition;
  /** The commit it was written on. */
  commit: string | null;
}

/** Where a line comment is, with the code it was written on. */
export function CodeExcerpt(props: CodeExcerptProps) {
  const place = () => {
    const { path, line, currentPath, currentLine } = props.position;
    const shownLine = currentLine ?? line;
    return `${currentPath ?? path}${shownLine === null ? "" : `:${shownLine}`}`;
  };
  return (
    <div class="excerpt-box">
      <p>
        <Show when={props.commit} fallback={<code>{place()}</code>}>
          {(commit) => (
            <a href={blobHref(commit(), props.position.path, props.position.line)}>
              <code>{place()}</code>
            </a>
          )}
        </Show>
        <Show when={props.position.isOutdated}>
          {" "}
          <span class="tag">outdated</span>
        </Show>
      </p>
      <Show when={props.position.excerpt.length > 0}>
        <table>
          <tbody>
            <For each={props.position.excerpt}>
              {(line) => (
                <tr>
                  <td class="line-number">{line.number}</td>
                  <td class="line-code" innerHTML={line.html} />
                </tr>
              )}
            </For>
          </tbody>
        </table>
      </Show>
    </div>
  );
}
