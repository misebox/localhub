import { expect, test } from "bun:test";
import { formatAge, formatMinute, isTimeZone } from "./format.ts";

test("a time is shown in the time zone given", () => {
  expect(formatMinute("2026-12-18T03:29:00Z", "Asia/Tokyo")).toBe("2026-12-18 12:29");
  expect(formatMinute("2026-12-18T03:29:00Z", "UTC")).toBe("2026-12-18 03:29");
  expect(formatMinute("2026-12-18T15:05:00Z", "America/Los_Angeles")).toBe("2026-12-18 07:05");
  expect(formatMinute("2026-12-18T15:00:00Z", "Asia/Tokyo")).toBe("2026-12-19 00:00");
});

test("a time zone is one the browser knows", () => {
  expect(isTimeZone("Asia/Tokyo")).toBe(true);
  expect(isTimeZone("Asia/Tokio")).toBe(false);
});

const now = Date.parse("2026-03-01T12:00:00Z");

test("an age is in the largest unit that fits", () => {
  expect(formatAge("2026-03-01T11:59:30Z", now)).toBe("just now");
  expect(formatAge("2026-03-01T11:59:00Z", now)).toBe("1 minute ago");
  expect(formatAge("2026-03-01T10:00:01Z", now)).toBe("1 hour ago");
  expect(formatAge("2026-02-27T12:00:00Z", now)).toBe("2 days ago");
  expect(formatAge("2025-12-30T12:00:00Z", now)).toBe("2 months ago");
  expect(formatAge("2024-01-01T12:00:00Z", now)).toBe("2 years ago");
});

test("a time after now, as from a page that is a little behind, is just now", () => {
  expect(formatAge("2026-03-01T12:00:40Z", now)).toBe("just now");
});
