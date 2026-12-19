/**
 * Patterns of branches and paths as lh reads them, as in the `paths` of GitHub
 * Actions: `*` is any text but `/`, `**` any text, `?` one character but `/`, and
 * a leading `!` excludes. For each name, the last line that matches decides.
 */

/** Why `patterns` cannot be a list, or null. */
export function problemOfList(patterns: readonly string[]): string | null {
  for (const pattern of patterns) {
    const body = pattern.startsWith("!") ? pattern.slice(1) : pattern;
    if (body === "") return pattern === "" ? "a pattern is empty" : "! needs a pattern after it";
    const codes = [...pattern].map((c) => c.charCodeAt(0));
    if (codes.some((code) => code < 0x20 || code === 0x7f)) {
      return "a pattern is one line of printable characters";
    }
  }
  if (patterns.length > 0 && patterns.every((pattern) => pattern.startsWith("!"))) {
    return "a list with only ! patterns matches nothing: add one to include";
  }
  return null;
}

/** Whether `name` is included: an empty list includes all. */
export function matches(patterns: readonly string[], name: string): boolean {
  if (patterns.length === 0) return true;
  let isIncluded = false;
  for (const pattern of patterns) {
    const isExclusion = pattern.startsWith("!");
    if (toRegExp(isExclusion ? pattern.slice(1) : pattern).test(name)) isIncluded = !isExclusion;
  }
  return isIncluded;
}

/** Whether any of `names` is included: an empty list includes all, even no names. */
export function matchesAny(patterns: readonly string[], names: readonly string[]): boolean {
  return patterns.length === 0 || names.some((name) => matches(patterns, name));
}

function toRegExp(pattern: string): RegExp {
  let source = "";
  for (let i = 0; i < pattern.length;) {
    const startsPart = i === 0 || pattern[i - 1] === "/";
    if (pattern.startsWith("**/", i) && startsPart) {
      source += "(?:.*/)?";
      i += 3;
    } else if (pattern.startsWith("**", i)) {
      source += ".*";
      i += 2;
    } else if (pattern[i] === "*") {
      source += "[^/]*";
      i += 1;
    } else if (pattern[i] === "?") {
      source += "[^/]";
      i += 1;
    } else {
      source += (pattern[i] ?? "").replace(/[.+^${}()|[\]\\]/g, "\\$&");
      i += 1;
    }
  }
  return new RegExp(`^${source}$`, "s");
}
