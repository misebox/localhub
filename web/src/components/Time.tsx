import { formatMinute } from "../format.ts";
import { timeZone } from "../timeZone.ts";

export function Time(props: { at: string }) {
  return <time datetime={props.at}>{formatMinute(props.at, timeZone())}</time>;
}
