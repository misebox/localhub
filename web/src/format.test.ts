import { expect, test } from "bun:test";
import { formatAge } from "./format.ts";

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
