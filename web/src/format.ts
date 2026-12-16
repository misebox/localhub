/** A UTC timestamp as local "YYYY-MM-DD HH:MM". */
export function formatMinute(timestamp: string): string {
  const date = new Date(timestamp);
  const day = [date.getFullYear(), date.getMonth() + 1, date.getDate()].map(pad).join("-");
  return `${day} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

const MINUTES_IN: readonly [unit: string, minutes: number][] = [
  ["year", 365 * 24 * 60],
  ["month", 30 * 24 * 60],
  ["day", 24 * 60],
  ["hour", 60],
  ["minute", 1],
];

/** How long before `now` it was, in the largest unit that fits. */
export function formatAge(timestamp: string, now: number): string {
  const minutes = (now - Date.parse(timestamp)) / 60_000;
  const [unit, size] = MINUTES_IN.find(([, length]) => minutes >= length) ?? [];
  if (unit === undefined || size === undefined) return "just now";
  return `${formatCount(Math.floor(minutes / size), unit)} ago`;
}

export function formatCount(count: number, noun: string): string {
  return `${count} ${noun}${count === 1 ? "" : "s"}`;
}

export function formatSize(bytes: number): string {
  if (bytes < 1000) return `${bytes} B`;
  if (bytes < 1_000_000) return `${(bytes / 1000).toFixed(1)} kB`;
  return `${(bytes / 1_000_000).toFixed(1)} MB`;
}

function pad(value: number): string {
  return String(value).padStart(2, "0");
}
