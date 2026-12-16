const SHORT_LENGTH = 7;

export function CommitLink(props: { hash: string }) {
  return (
    <a class="commit-link" href={`/commit/${props.hash}`}>
      <code>{props.hash.slice(0, SHORT_LENGTH)}</code>
    </a>
  );
}
