import { formatMinute } from "../format.ts";

export function Time(props: { at: string }) {
  return <time datetime={props.at}>{formatMinute(props.at)}</time>;
}
