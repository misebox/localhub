import { formatCount } from "../format.ts";
import { Button } from "../ui";
import { findThread, isUnresolved, stepThread, type Thread } from "./timeline.ts";

interface CommentNavProps {
  threads: readonly Thread[];
  target: number | null;
  onMove: (comment: number) => void;
}

export function CommentNav(props: CommentNavProps) {
  const position = () => findThread(props.threads, props.target) + 1;
  const unresolved = () => props.threads.filter(isUnresolved).length;

  function move(by: 1 | -1): void {
    const next = stepThread(props.threads, props.target, by);
    if (next !== null) props.onMove(next);
  }

  return (
    <nav class="comment-nav" aria-label="Comments">
      <Button size="sm" onClick={() => move(-1)}>
        Prev
      </Button>
      <span>
        {position() > 0 ? `${position()} / ` : ""}
        {formatCount(props.threads.length, "comment")}, {unresolved()} unresolved
      </span>
      <Button size="sm" onClick={() => move(1)}>
        Next
      </Button>
    </nav>
  );
}
