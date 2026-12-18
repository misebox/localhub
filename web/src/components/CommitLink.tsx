import { commitHref } from "../paths.ts";

const SHORT_LENGTH = 7;

export function CommitLink(props: { hash: string }) {
  return (
    <a class="commit-link" href={commitHref(props.hash)}>
      <code>{props.hash.slice(0, SHORT_LENGTH)}</code>
    </a>
  );
}
