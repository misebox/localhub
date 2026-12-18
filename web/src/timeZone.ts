import { createSignal } from "solid-js";
import { isTimeZone } from "./format.ts";

const [zone, setZone] = createSignal<string | undefined>(undefined);

/** The time zone the pages show times in: the global time_zone, or undefined for the browser's. */
export const timeZone = zone;

/** Shows times in `name`; an empty name, or one the browser does not know, is the browser's own. */
export function setTimeZone(name: string): void {
  setZone(name !== "" && isTimeZone(name) ? name : undefined);
}
