/** A link to a pull request without the scheme, such as github.com/owner/repo/pull/12. */
export function PullRequestLink(props: { url: string }) {
  return (
    <a href={props.url} target="_blank" rel="noreferrer">
      {props.url.replace(/^https?:\/\//, "")}
    </a>
  );
}
