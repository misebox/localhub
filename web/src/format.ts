/** A UTC timestamp as "YYYY-MM-DD HH:MM" in `timeZone`, or in the browser's without one. */
export function formatMinute(timestamp: string, timeZone?: string): string {
  return formatSecond(timestamp, timeZone).slice(0, 16);
}

/** A UTC timestamp as "YYYY-MM-DD HH:MM:SS" in `timeZone`, or in the browser's without one. */
export function formatSecond(timestamp: string, timeZone?: string): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hourCycle: "h23",
  }).formatToParts(new Date(timestamp));
  const part = (type: Intl.DateTimeFormatPartTypes) =>
    parts.find((p) => p.type === type)?.value ?? "";
  return `${part("year")}-${part("month")}-${part("day")} ${part("hour")}:${part("minute")}:${part("second")}`;
}

/** Whether the browser knows `name` as a time zone. */
export function isTimeZone(name: string): boolean {
  try {
    return new Intl.DateTimeFormat("en-US", { timeZone: name }).resolvedOptions().timeZone !== "";
  } catch {
    return false;
  }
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

const BYTE_UNITS = ["B", "KB", "MB", "GB", "TB"] as const;

/** Bytes in the largest unit under 1000, with one decimal under 10: "820 B", "2.4 MB", "36 GB". */
export function formatBytes(bytes: number): string {
  let value = bytes;
  let unit = 0;
  // 999.5 would show as 1000.
  while (value >= 999.5 && unit < BYTE_UNITS.length - 1) {
    value /= 1000;
    unit += 1;
  }
  const shown = unit === 0 || value >= 10 ? Math.round(value) : value.toFixed(1);
  return `${shown} ${BYTE_UNITS[unit]}`;
}

export function formatSize(bytes: number): string {
  if (bytes < 1000) return `${bytes} B`;
  if (bytes < 1_000_000) return `${(bytes / 1000).toFixed(1)} kB`;
  return `${(bytes / 1_000_000).toFixed(1)} MB`;
}
