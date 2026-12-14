//! References written in issues, comments and review findings:
//!
//!   issue#3, review#2            the issue or review
//!   issue#3@src/a.zig:10         a file on issue #3's branch, line 10
//!   review#2@main:src/a.zig:10-20  on the branch main, lines 10 to 20
//!   @src/a.zig                   a file on the branch of the issue or
//!                                review the text is in
//!
//! Parts left out come from where the reference is written. In lh serve a
//! file reference links to "blob/<branch>/<path>#L10-L20", relative to the
//! site, so the link holds no host or token.

const std = @import("std");
const Io = std.Io;
const ids = @import("ids.zig");

pub const Kind = enum { issue, review };

pub const Ref = struct {
    kind: ?Kind = null,
    /// Padded, such as "003". Set with kind.
    id: []const u8 = "",
    branch: ?[]const u8 = null,
    path: ?[]const u8 = null,
    /// Lines; 0 when not given. last == first for one line.
    first: u32 = 0,
    last: u32 = 0,
    /// Bytes of the text it was read from.
    len: usize,
};

/// What fills in the parts a reference leaves out.
pub const Context = struct {
    /// Branch of the issue or review the text belongs to, else the base branch.
    branch: ?[]const u8 = null,
    lookup: ?*const anyopaque = null,
    /// The branch of issue or review `id` ("003"), or null.
    branchOf: ?*const fn (lookup: *const anyopaque, kind: Kind, id: []const u8) ?[]const u8 = null,

    /// The branch a file reference points into, or null if none is known.
    pub fn branchFor(self: Context, r: Ref) ?[]const u8 {
        if (r.branch) |b| return b;
        if (r.kind) |k| {
            if (self.branchOf) |f| {
                if (self.lookup) |l| {
                    if (f(l, k, r.id)) |b| return b;
                }
            }
        }
        return self.branch;
    }
};

/// A reference at the start of `s`, or null. `buf` holds the padded id.
/// The caller checks that `s` does not start inside a word.
pub fn parse(s: []const u8, buf: *ids.Buf) ?Ref {
    var r: Ref = .{ .len = 0 };
    var i: usize = 0;
    for ([_]struct { []const u8, Kind }{ .{ "issue#", .issue }, .{ "review#", .review } }) |p| {
        if (!std.mem.startsWith(u8, s, p[0])) continue;
        var end = p[0].len;
        while (end < s.len and std.ascii.isDigit(s[end])) end += 1;
        if (end == p[0].len) return null;
        r.kind = p[1];
        r.id = ids.normalize(buf, s[p[0].len..end]) catch return null;
        i = end;
        break;
    }
    if (i < s.len and s[i] == '@') {
        const spec_end = specEnd(s, i + 1);
        if (!file(&r, s[i + 1 .. spec_end])) return if (r.kind != null) finish(r, i) else null;
        // A bare "@word" is too common in prose; ask for something path-like.
        if (r.kind == null and r.branch == null) {
            const p = r.path orelse return null;
            if (std.mem.findAny(u8, p, "./") == null) return null;
        }
        return finish(r, spec_end);
    }
    return if (r.kind != null) finish(r, i) else null;
}

fn finish(r: Ref, len: usize) Ref {
    var out = r;
    out.len = len;
    return out;
}

/// End of "branch:path:lines" starting at `start`: up to a space or a quote,
/// without the punctuation that ends a sentence.
fn specEnd(s: []const u8, start: usize) usize {
    var end = start;
    while (end < s.len and !std.ascii.isWhitespace(s[end]) and std.mem.findScalar(u8, "<>\"'`()[]{}", s[end]) == null) end += 1;
    while (end > start and std.mem.findScalar(u8, ".,;:!?", s[end - 1]) != null) end -= 1;
    return end;
}

/// Fill branch, path and lines from "main:src/a.zig:10-20". False if it is
/// not a file reference.
fn file(r: *Ref, spec: []const u8) bool {
    var rest = spec;
    if (std.mem.findScalarLast(u8, rest, ':')) |colon| {
        if (lines(rest[colon + 1 ..])) |l| {
            r.first = l[0];
            r.last = l[1];
            rest = rest[0..colon];
        }
    }
    // Branch names cannot hold ':'.
    if (std.mem.findScalar(u8, rest, ':')) |colon| {
        if (colon == 0) return false;
        r.branch = rest[0..colon];
        rest = rest[colon + 1 ..];
    }
    if (rest.len == 0 or rest[0] == '/') return false;
    r.path = rest;
    return true;
}

/// "10" -> {10, 10}; "10-20" -> {10, 20}.
fn lines(s: []const u8) ?[2]u32 {
    const dash = std.mem.findScalar(u8, s, '-');
    const first = std.fmt.parseInt(u32, s[0 .. dash orelse s.len], 10) catch return null;
    const last = if (dash) |d| std.fmt.parseInt(u32, s[d + 1 ..], 10) catch return null else first;
    if (first == 0 or last < first) return null;
    return .{ first, last };
}

/// "blob/<branch>/<path>#L10-L20", percent-encoded.
pub fn writeBlobHref(w: *Io.Writer, branch: []const u8, path: []const u8, first: u32, last: u32) !void {
    try w.writeAll("blob/");
    try writeEncoded(w, branch);
    try w.writeAll("/");
    try writeEncoded(w, path);
    if (first > 0) try w.print("#L{d}", .{first});
    if (last > first) try w.print("-L{d}", .{last});
}

/// Percent-encode everything but letters, digits, "-._~" and "/".
pub fn writeEncoded(w: *Io.Writer, s: []const u8) !void {
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-._~/", c) != null) {
            try w.writeByte(c);
        } else {
            try w.print("%{X:0>2}", .{c});
        }
    }
}

/// Undo percent-encoding. Null if it is malformed or decodes to a control
/// character. Caller owns the result.
pub fn decode(allocator: std.mem.Allocator, s: []const u8) !?[]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        var c = s[i];
        if (c == '%') {
            if (i + 2 >= s.len) {
                out.deinit(allocator);
                return null;
            }
            c = std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch {
                out.deinit(allocator);
                return null;
            };
            i += 2;
        }
        if (std.ascii.isControl(c)) {
            out.deinit(allocator);
            return null;
        }
        try out.append(allocator, c);
    }
    return try out.toOwnedSlice(allocator);
}

test parse {
    var buf: ids.Buf = undefined;
    const a = parse("issue#3 next", &buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(Kind.issue, a.kind orelse return error.TestUnexpectedResult);
    try std.testing.expectEqualStrings("003", a.id);
    try std.testing.expectEqual(@as(usize, 7), a.len);
    try std.testing.expect(a.path == null);

    const b = parse("review#12@main:src/a.zig:10-20.", &buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("012", b.id);
    try std.testing.expectEqualStrings("main", b.branch orelse "");
    try std.testing.expectEqualStrings("src/a.zig", b.path orelse "");
    try std.testing.expectEqual(@as(u32, 10), b.first);
    try std.testing.expectEqual(@as(u32, 20), b.last);
    try std.testing.expectEqual(@as(usize, 30), b.len);

    const c = parse("@feature/x:a.zig", &buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("feature/x", c.branch orelse "");
    try std.testing.expectEqualStrings("a.zig", c.path orelse "");
    try std.testing.expectEqual(@as(u32, 0), c.first);

    const d = parse("@src/a.zig:7)", &buf) orelse return error.TestUnexpectedResult;
    try std.testing.expect(d.branch == null);
    try std.testing.expectEqualStrings("src/a.zig", d.path orelse "");
    try std.testing.expectEqual(@as(u32, 7), d.last);
    try std.testing.expectEqual(@as(usize, 12), d.len);

    try std.testing.expect(parse("@here", &buf) == null);
    try std.testing.expect(parse("issue#", &buf) == null);
    try std.testing.expect(parse("@/etc/passwd", &buf) == null);
    // A reference without a usable file part is still the issue.
    const e = parse("issue#4@ x", &buf) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 7), e.len);
}

test writeBlobHref {
    var buf: [128]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try writeBlobHref(&w, "feature/x", "docs/a b&c.md", 3, 5);
    try std.testing.expectEqualStrings("blob/feature/x/docs/a%20b%26c.md#L3-L5", w.buffered());
}

test decode {
    const a = std.testing.allocator;
    const out = try decode(a, "docs/a%20b%26c.md") orelse return error.TestUnexpectedResult;
    defer a.free(out);
    try std.testing.expectEqualStrings("docs/a b&c.md", out);
    try std.testing.expect(try decode(a, "a%2") == null);
    try std.testing.expect(try decode(a, "a%0A") == null);
}
