//! References in texts, and the URLs they become:
//!
//!   #13, issue#13, proposal#13   an item
//!   #13.2                        a comment of it
//!   #13@src/a.zig:10             a file on its branch, at line 10
//!   #13@main:src/a.zig:10-20     on the branch main
//!   @src/a.zig                   on the branch of the item the text is in
//!   review#2                     the proposal that has the old review 2

const std = @import("std");

const Writer = std.Io.Writer;

pub const Ref = struct {
    /// Null for "@src/a.zig".
    item: ?Item = null,
    branch: ?[]const u8 = null,
    path: ?[]const u8 = null,
    line: ?u32 = null,
    /// Bytes of the text it was read from.
    len: usize,
};

pub const Item = struct {
    id: u32,
    comment: ?u32 = null,
    is_review: bool = false,
};

/// A reference at the start of `text`, which must not be inside a word.
pub fn parse(text: []const u8) ?Ref {
    const item, const item_end = parseItem(text) orelse .{ null, 0 };
    const only_item: ?Ref = if (item != null) .{ .item = item, .len = item_end } else null;
    if (item_end == text.len or text[item_end] != '@') return only_item;
    const end = endOfPlace(text, item_end + 1);
    var ref = parsePlace(text[item_end + 1 .. end]) orelse return only_item;
    // "@word" is common in prose.
    if (item == null and ref.branch == null and std.mem.findAny(u8, ref.path orelse "", "./") == null) return null;
    ref.item = item;
    ref.len = end;
    return ref;
}

fn parseItem(text: []const u8) ?struct { Item, usize } {
    const start = for ([_][]const u8{ "#", "issue#", "proposal#", "review#" }) |prefix| {
        if (std.mem.startsWith(u8, text, prefix)) break prefix.len;
    } else return null;
    const id, var end = parseNumber(text, start) orelse return null;
    var comment: ?u32 = null;
    if (end < text.len and text[end] == '.') {
        if (parseNumber(text, end + 1)) |number| comment, end = number;
    }
    return .{ .{ .id = id, .comment = comment, .is_review = text[0] == 'r' }, end };
}

/// The number at `start` and where it ends.
fn parseNumber(text: []const u8, start: usize) ?struct { u32, usize } {
    var end = start;
    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
    const number = std.fmt.parseInt(u32, text[start..end], 10) catch return null;
    if (end < text.len and (std.ascii.isAlphabetic(text[end]) or text[end] == '_')) return null;
    return .{ number, end };
}

/// Up to a space, a quote or a bracket, without the punctuation that ends a sentence.
fn endOfPlace(text: []const u8, start: usize) usize {
    const end = std.mem.findAnyPos(u8, text, start, " \t\r\n<>\"'`()[]{}") orelse text.len;
    return start + std.mem.trimEnd(u8, text[start..end], ".,;:!?").len;
}

/// "main:src/a.zig:10-20". A branch name has no ":".
fn parsePlace(place: []const u8) ?Ref {
    var ref: Ref = .{ .len = 0 };
    var rest = place;
    if (std.mem.findScalarLast(u8, rest, ':')) |colon| {
        const lines = rest[colon + 1 ..];
        if (std.fmt.parseInt(u32, lines[0 .. std.mem.findScalar(u8, lines, '-') orelse lines.len], 10)) |line| {
            ref.line = line;
            rest = rest[0..colon];
        } else |_| {}
    }
    if (std.mem.findScalar(u8, rest, ':')) |colon| {
        if (colon == 0) return null;
        ref.branch = rest[0..colon];
        rest = rest[colon + 1 ..];
    }
    if (rest.len == 0 or rest[0] == '/') return null;
    ref.path = rest;
    return ref;
}

/// The page of a file in a branch or commit.
pub fn writeBlobHref(w: *Writer, at: []const u8, path: []const u8, line: ?u32) !void {
    try w.writeAll("/blob/");
    try writeEncoded(w, at);
    try w.writeByte('/');
    try writeEncoded(w, path);
    if (line) |number| try w.print("#L{d}", .{number});
}

/// Where the content of an attachment is.
pub fn fileUrl(arena: std.mem.Allocator, attachment: u32, name: []const u8) ![]const u8 {
    var out: Writer.Allocating = .init(arena);
    out.writer.print("/files/{d}/", .{attachment}) catch return error.OutOfMemory;
    writeEncoded(&out.writer, name) catch return error.OutOfMemory;
    return out.written();
}

/// Percent-encodes all but letters, digits, "-._~" and "/".
pub fn writeEncoded(w: *Writer, text: []const u8) !void {
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-._~/", c) != null) {
            try w.writeByte(c);
        } else {
            try w.print("%{X:0>2}", .{c});
        }
    }
}

/// Undoes percent-encoding. Null if it is malformed or has a control character.
pub fn decode(arena: std.mem.Allocator, text: []const u8) !?[]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        var c = text[i];
        if (c == '%') {
            if (i + 2 >= text.len) return null;
            c = std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16) catch return null;
            i += 2;
        }
        if (std.ascii.isControl(c)) return null;
        out.appendAssumeCapacity(c);
    }
    return out.items;
}

const testing = std.testing;

test parse {
    const cases = [_]struct { []const u8, Ref }{
        .{ "#13 and", .{ .item = .{ .id = 13 }, .len = 3 } },
        .{ "#13.2.", .{ .item = .{ .id = 13, .comment = 2 }, .len = 5 } },
        .{ "#13.", .{ .item = .{ .id = 13 }, .len = 3 } },
        .{ "issue#007", .{ .item = .{ .id = 7 }, .len = 9 } },
        .{ "review#2,", .{ .item = .{ .id = 2, .is_review = true }, .len = 8 } },
        .{ "#3@src/a.zig:10.", .{ .item = .{ .id = 3 }, .path = "src/a.zig", .line = 10, .len = 15 } },
        .{ "#3@main:a.zig:1-9)", .{ .item = .{ .id = 3 }, .branch = "main", .path = "a.zig", .line = 1, .len = 17 } },
        .{ "#3@ x", .{ .item = .{ .id = 3 }, .len = 2 } },
        .{ "@src/a.zig, ", .{ .path = "src/a.zig", .len = 10 } },
    };
    for (cases) |case| try testing.expectEqualDeep(@as(?Ref, case[1]), parse(case[0]));
    for ([_][]const u8{ "#", "#x", "#1a", "issue 3", "@user", "@/etc/x", "#99999999999" }) |text| {
        try testing.expectEqual(null, parse(text));
    }
}

test decode {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("a b/あ", (try decode(arena.allocator(), "a%20b/%E3%81%82")).?);
    for ([_][]const u8{ "%", "%4", "%zz", "a%0Ab" }) |text| {
        try testing.expectEqual(null, try decode(arena.allocator(), text));
    }
}
