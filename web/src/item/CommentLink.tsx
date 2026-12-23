import { itemHref } from "../paths.ts";
import { useItem } from "./ItemContext.ts";

export function CommentLink(props: { comment: number }) {
  const { item } = useItem();
  return (
    <a class="permalink" href={itemHref(item.kind, item.id, `#${props.comment}`)} noscroll>
      #{item.id}.{props.comment}
    </a>
  );
}
