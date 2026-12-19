//! Patterns of branches and paths, written as in the `paths` of GitHub Actions:
//! `*` is any text but `/`, `**` any text, `?` one character but `/`, and a
//! leading `!` excludes. For each name, the last line that matches decides.

const std = @import("std");

const Allocator = std.mem.Allocator;

/// Why `pattern` cannot be a line of a list, or null.
pub fn problemOf(pattern: []const u8) ?[]const u8 {
    const body = if (std.mem.startsWith(u8, pattern, "!")) pattern[1..] else pattern;
    if (body.len == 0) return if (pattern.len == 0) "a pattern is empty" else "! needs a pattern after it";
    for (pattern) |c| if (c < 0x20 or c == 0x7f) return "a pattern is one line of printable characters";
    return null;
}

/// Why `patterns` cannot be a list, or null. Only exclusions match nothing.
pub fn problemOfList(patterns: []const []const u8) ?[]const u8 {
    for (patterns) |pattern| if (problemOf(pattern)) |problem| return problem;
    for (patterns) |pattern| {
        if (!isExclusion(pattern)) return null;
    }
    return if (patterns.len > 0) "a list with only ! patterns matches nothing: add one to include" else null;
}

fn isExclusion(pattern: []const u8) bool {
    return std.mem.startsWith(u8, pattern, "!");
}

/// Whether `name` is included: an empty list includes all.
pub fn matches(arena: Allocator, patterns: []const []const u8, name: []const u8) !bool {
    if (patterns.len == 0) return true;
    var is_included = false;
    for (patterns) |pattern| {
        const is_exclusion = isExclusion(pattern);
        const body = if (is_exclusion) pattern[1..] else pattern;
        if (try matchOne(arena, body, name)) is_included = !is_exclusion;
    }
    return is_included;
}

/// Whether any of `names` is included: an empty list includes all, even no names.
pub fn matchesAny(arena: Allocator, patterns: []const []const u8, names: []const []const u8) !bool {
    if (patterns.len == 0) return true;
    for (names) |name| if (try matches(arena, patterns, name)) return true;
    return false;
}

const Token = union(enum) {
    literal: u8,
    /// `?`
    one,
    /// `*`
    star,
    /// `**`
    globstar,
    /// `**/` at the start of a part: no directories or some.
    directories,
};

fn tokenize(arena: Allocator, pattern: []const u8) ![]Token {
    var tokens: std.ArrayList(Token) = .empty;
    var i: usize = 0;
    while (i < pattern.len) {
        const c = pattern[i];
        if (c == '?') {
            try tokens.append(arena, .one);
            i += 1;
        } else if (c != '*') {
            try tokens.append(arena, .{ .literal = c });
            i += 1;
        } else if (i + 1 < pattern.len and pattern[i + 1] == '*') {
            const starts_part = i == 0 or pattern[i - 1] == '/';
            if (starts_part and i + 2 < pattern.len and pattern[i + 2] == '/') {
                try tokens.append(arena, .directories);
                i += 3;
            } else {
                try tokens.append(arena, .globstar);
                i += 2;
            }
        } else {
            try tokens.append(arena, .star);
            i += 1;
        }
    }
    return tokens.items;
}

/// Whether one pattern without `!` matches all of `text`. Takes time in
/// proportion to the pattern's length times the text's.
fn matchOne(arena: Allocator, pattern: []const u8, text: []const u8) !bool {
    const tokens = try tokenize(arena, pattern);
    // rest[j]: whether the tokens after the current one match text[j..].
    var rest = try arena.alloc(bool, text.len + 1);
    var current = try arena.alloc(bool, text.len + 1);
    @memset(rest, false);
    rest[text.len] = true;
    var i = tokens.len;
    while (i > 0) {
        i -= 1;
        var ends_at_slash = false;
        var j = text.len + 1;
        while (j > 0) {
            j -= 1;
            const has_char = j < text.len;
            current[j] = switch (tokens[i]) {
                .literal => |c| has_char and text[j] == c and rest[j + 1],
                .one => has_char and text[j] != '/' and rest[j + 1],
                .star => rest[j] or (has_char and text[j] != '/' and current[j + 1]),
                .globstar => rest[j] or (has_char and current[j + 1]),
                .directories => blk: {
                    ends_at_slash = has_char and ((text[j] == '/' and rest[j + 1]) or ends_at_slash);
                    break :blk rest[j] or ends_at_slash;
                },
            };
        }
        std.mem.swap([]bool, &rest, &current);
    }
    return rest[0];
}

const testing = std.testing;

fn expectMatch(pattern: []const u8, text: []const u8, expected: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const got = try matchOne(arena.allocator(), pattern, text);
    if (got != expected) {
        std.debug.print("{s} on {s}: expected {}, got {}\n", .{ pattern, text, expected, got });
        return error.TestUnexpectedResult;
    }
}

test "literal text matches only itself" {
    try expectMatch("main", "main", true);
    try expectMatch("main", "Main", false);
    try expectMatch("main", "mainline", false);
    try expectMatch("main", "mai", false);
    try expectMatch("", "", true);
    try expectMatch("a.b+c[d]", "a.b+c[d]", true);
}

test "* is any text but /" {
    try expectMatch("*", "", true);
    try expectMatch("*", "main", true);
    try expectMatch("*", "feature/x", false);
    try expectMatch("feature/*", "feature/login", true);
    try expectMatch("feature/*", "feature/", true);
    try expectMatch("feature/*", "feature/a/b", false);
    try expectMatch("*.ts", "app.ts", true);
    try expectMatch("*.ts", "src/app.ts", false);
    try expectMatch("src/*.ts", "src/app.ts", true);
    try expectMatch("a*b*c", "aXbYc", true);
    try expectMatch("a*b*c", "abc", true);
    try expectMatch("a*b*c", "aXcYb", false);
}

test "? is one character but /" {
    try expectMatch("v?", "v1", true);
    try expectMatch("v?", "v", false);
    try expectMatch("v?", "v10", false);
    try expectMatch("a?b", "a/b", false);
}

test "** is any text with /" {
    try expectMatch("**", "", true);
    try expectMatch("**", "a/b/c.ts", true);
    try expectMatch("src/**", "src/a.ts", true);
    try expectMatch("src/**", "src/a/b/c.ts", true);
    try expectMatch("src/**", "src", false);
    try expectMatch("src/**", "lib/src/a.ts", false);
    try expectMatch("**.js", "a.js", true);
    try expectMatch("**.js", "deep/dir/a.js", true);
    try expectMatch("releases/**-alpha", "releases/beta/3-alpha", true);
    try expectMatch("a**b", "a/x/b", true);
    try expectMatch("a**/b", "a/b", true);
    try expectMatch("a**/b", "ab", false);
}

test "**/ at the start of a part is no directories or some" {
    try expectMatch("**/*.js", "a.js", true);
    try expectMatch("**/*.js", "x/y/a.js", true);
    try expectMatch("**/docs/**", "docs/hello.md", true);
    try expectMatch("**/docs/**", "dir/docs/my-file.txt", true);
    try expectMatch("**/docs/**", "space/docs/plan/space.doc", true);
    try expectMatch("**/docs/**", "mydocs/a.md", false);
    try expectMatch("src/**/*.test.ts", "src/a.test.ts", true);
    try expectMatch("src/**/*.test.ts", "src/x/y/a.test.ts", true);
    try expectMatch("src/**/*.test.ts", "src/x/a.ts", false);
    try expectMatch("src/**/b", "src/xb", false);
    try expectMatch("a/**/**/b", "a/b", true);
    try expectMatch("a/**/**/b", "a/xb", false);
    try expectMatch("**/", "a/", true);
    try expectMatch("**/", "", true);
}

test "many stars take no long time" {
    const text: [200]u8 = @splat('a');
    try expectMatch("**a**a**a**a**a**a**a**a**b", &text, false);
    try expectMatch("*a*a*a*a*a*a*a*a*b", &text, false);
}

fn expectList(patterns: []const []const u8, name: []const u8, expected: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(expected, try matches(arena.allocator(), patterns, name));
}

test "the last matching line decides, and no match is not included" {
    try expectList(&.{}, "anything", true);
    try expectList(&.{"src/**"}, "src/a.ts", true);
    try expectList(&.{"src/**"}, "docs/a.md", false);
    const tests_excluded: []const []const u8 = &.{ "src/**", "!src/**/*.test.ts" };
    try expectList(tests_excluded, "src/a.ts", true);
    try expectList(tests_excluded, "src/a.test.ts", false);
    try expectList(tests_excluded, "src/x/a.test.ts", false);
    try expectList(tests_excluded, "README.md", false);
    const included_again: []const []const u8 = &.{ "src/**", "!src/**/*.test.ts", "src/keep.test.ts" };
    try expectList(included_again, "src/keep.test.ts", true);
    try expectList(included_again, "src/other.test.ts", false);
    const excluded_first: []const []const u8 = &.{ "!main", "*" };
    try expectList(excluded_first, "main", true);
    const branches: []const []const u8 = &.{ "releases/**", "!releases/**-alpha" };
    try expectList(branches, "releases/10", true);
    try expectList(branches, "releases/beta/3-alpha", false);
    try expectList(branches, "main", false);
}

test matchesAny {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const patterns: []const []const u8 = &.{ "src/**", "!src/**/*.test.ts" };
    try testing.expect(try matchesAny(a, patterns, &.{ "README.md", "src/a.ts" }));
    try testing.expect(!try matchesAny(a, patterns, &.{ "README.md", "src/a.test.ts" }));
    try testing.expect(!try matchesAny(a, patterns, &.{}));
    try testing.expect(try matchesAny(a, &.{}, &.{}));
}

test problemOf {
    for ([_][]const u8{ "main", "!src/**", "a b", "*", "日本語/**" }) |pattern| try testing.expectEqual(null, problemOf(pattern));
    for ([_][]const u8{ "", "!", "a\nb", "a\tb", "a\x00" }) |pattern| try testing.expect(problemOf(pattern) != null);
}

test problemOfList {
    try testing.expectEqual(null, problemOfList(&.{}));
    try testing.expectEqual(null, problemOfList(&.{ "src/**", "!src/x" }));
    try testing.expectEqual(null, problemOfList(&.{ "!src/x", "src/**" }));
    try testing.expect(problemOfList(&.{"!src/x"}) != null);
    try testing.expect(problemOfList(&.{ "!a", "!b" }) != null);
    try testing.expect(problemOfList(&.{ "src/**", "" }) != null);
}
