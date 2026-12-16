import { commitsHref } from "../paths.ts";

export function BranchLink(props: { branch: string }) {
  return (
    <a class="branch" href={commitsHref(props.branch)}>
      <code>{props.branch}</code>
    </a>
  );
}
