export function BranchLink(props: { branch: string }) {
  return (
    <a class="branch" href={`/commits/${encodeURI(props.branch)}`}>
      <code>{props.branch}</code>
    </a>
  );
}
