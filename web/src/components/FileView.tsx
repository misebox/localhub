import { Loading, Show } from "solid-js";
import { createRemote } from "../api/createRemote.ts";
import type { FileContent } from "../api/types.ts";
import { blobHref } from "../paths.ts";
import { Skeleton } from "../ui";

/** A text file read whole, such as a README: Markdown formatted, other text as is. */
export function FileView(props: { branch: string; path: string }) {
  const file = createRemote<FileContent>(
    () => `/api/blob?${new URLSearchParams({ at: `${props.branch}/${props.path}` })}`,
  );
  return (
    <Loading fallback={<Skeleton height="8rem" />}>
      <section class="readme" aria-label={props.path}>
        <h2>
          <a href={blobHref(props.branch, props.path)}>{props.path}</a>
        </h2>
        <Show
          when={file().html}
          fallback={<pre class="readme-text" innerHTML={file().lines.join("\n")} />}
        >
          {(html) => <div class="prose" innerHTML={html()} />}
        </Show>
      </section>
    </Loading>
  );
}
