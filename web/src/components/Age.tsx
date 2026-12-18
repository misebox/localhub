import { createSignal } from "solid-js";
import { formatAge, formatMinute } from "../format.ts";
import { timeZone } from "../timeZone.ts";

const MINUTE_MS = 60_000;

const [now, setNow] = createSignal(Date.now());
setInterval(() => setNow(Date.now()), MINUTE_MS);

/** How long ago it was, with the exact time on hover. */
export function Age(props: { at: string }) {
  return (
    <time datetime={props.at} title={formatMinute(props.at, timeZone())}>
      {formatAge(props.at, now())}
    </time>
  );
}
