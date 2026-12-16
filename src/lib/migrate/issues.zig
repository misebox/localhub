//! Reads the parts of an issue file, and the log of an issue, as older versions
//! of lh wrote them.

const std = @import("std");
const files = @import("../files.zig");
const paths = @import("../paths.zig");

const Allocator = std.mem.Allocator;

pub const dir = paths.localhub_dir ++ "/issues";

// ---- Frontmatter ----

/// Value of "field: value" inside the leading --- block.
pub fn frontmatterField(content: []const u8, field: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, content, '\n');
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, lines.first(), "\r"), "---")) return null;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.eql(u8, line, "---")) return null;
        if (std.mem.startsWith(u8, line, field) and line.len > field.len and line[field.len] == ':') {
            return std.mem.trim(u8, line[field.len + 1 ..], " \t");
        }
    }
    return null;
}

// ---- Edited files ----

/// The "### auto" sections, which list edited files, taken out of an issue.
pub const AutoSplit = struct {
    text: []const u8,
    /// Each path once.
    files: []const []const u8,
};

pub fn splitAuto(arena: Allocator, content: []const u8) !AutoSplit {
    var kept: std.ArrayList([]const u8) = .empty;
    var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
    var is_auto = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, "#")) is_auto = std.mem.eql(u8, line, "### auto");
        if (!is_auto) {
            try kept.append(arena, raw);
        } else if (std.mem.startsWith(u8, line, "- ")) try seen.put(arena, line[2..], {});
    }
    return .{ .text = try std.mem.join(arena, "\n", kept.items), .files = seen.keys() };
}

// ---- Comments ----

/// A "### 2026-12-15" or "### 2026-12-15 10:32:05" section.
pub const Comment = struct { at: []const u8, text: []const u8 };

pub const CommentSplit = struct {
    /// The text before the first comment.
    head: []const u8,
    comments: []const Comment,
};

/// `content` is without its "### auto" sections.
pub fn splitComments(arena: Allocator, content: []const u8) !CommentSplit {
    var list: std.ArrayList(Comment) = .empty;
    var head: ?[]const u8 = null;
    var at: []const u8 = "";
    var text_start: usize = 0;
    var line_start: usize = 0;
    while (line_start < content.len) {
        const line_end = std.mem.findScalarPos(u8, content, line_start, '\n') orelse content.len;
        if (commentTime(std.mem.trimEnd(u8, content[line_start..line_end], "\r "))) |time| {
            if (head == null) {
                head = content[0..line_start];
            } else try list.append(arena, .{ .at = at, .text = trim(content[text_start..line_start]) });
            at = time;
            text_start = line_end;
        }
        line_start = line_end + 1;
    }
    if (head != null) try list.append(arena, .{ .at = at, .text = trim(content[@min(text_start, content.len)..]) });
    return .{ .head = head orelse content, .comments = list.items };
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \r\n");
}

fn commentTime(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, "### ")) return null;
    const time = line["### ".len..];
    const pattern = "0000-00-00 00:00:00";
    if (time.len != "0000-00-00".len and time.len != pattern.len) return null;
    for (time, pattern[0..time.len]) |c, expected| {
        if (if (expected == '0') !std.ascii.isDigit(c) else c != expected) return null;
    }
    return time;
}

// ---- Log ----

/// A line of `log/<id>.log`: "<local time>\t<kind>\t<detail>".
pub const Event = struct { at: []const u8, kind: EventKind, detail: []const u8 };

pub const EventKind = enum {
    created,
    /// detail: the branch
    started,
    /// detail: the branch
    linked,
    /// detail: the reason
    blocked,
    unblocked,
    closed,
    /// detail: the review
    review_started,
    /// detail: "<review> <approve|request-changes|cancelled>"
    review_verdict,
    /// detail: "<review> <commit> <branch> <base>"
    merged,
};

/// The events of issue `id` ("003"), oldest first. Other kinds are skipped.
pub fn readLog(arena: Allocator, io: std.Io, id: []const u8) ![]Event {
    const path = try std.fmt.allocPrint(arena, "{s}/log/{s}.log", .{ dir, id });
    const text = try files.readOptional(io, arena, path, 16 << 20) orelse return &.{};
    var list: std.ArrayList(Event) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        const at = fields.first();
        const kind = std.meta.stringToEnum(EventKind, fields.next() orelse continue) orelse continue;
        try list.append(arena, .{ .at = at, .kind = kind, .detail = fields.rest() });
    }
    return list.items;
}

const testing = std.testing;

test frontmatterField {
    const doc = "---\nid: 001\ntitle: Hello\nempty:\n---\n\nother: no\n";
    try testing.expectEqualStrings("Hello", frontmatterField(doc, "title") orelse "");
    try testing.expectEqualStrings("", frontmatterField(doc, "empty") orelse "?");
    try testing.expectEqual(null, frontmatterField(doc, "titl"));
    try testing.expectEqual(null, frontmatterField(doc, "other"));
}

test "an issue file is split into its text, comments and edited files" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const split = try splitAuto(arena.allocator(),
        \\# T
        \\
        \\x
        \\### Notes
        \\
        \\### 2026-12-14
        \\
        \\old
        \\
        \\### auto
        \\
        \\Edited 1 file:
        \\- a.zig
        \\
        \\### 2026-12-15 10:32:05
        \\
        \\new
        \\one
        \\
        \\### auto
        \\
        \\- a.zig
        \\
    );
    try testing.expectEqual(1, split.files.len);
    try testing.expectEqualStrings("a.zig", split.files[0]);
    const parts = try splitComments(arena.allocator(), split.text);
    try testing.expectEqualStrings("# T\n\nx\n### Notes\n\n", parts.head);
    try testing.expectEqual(2, parts.comments.len);
    try testing.expectEqualStrings("2026-12-14", parts.comments[0].at);
    try testing.expectEqualStrings("old", parts.comments[0].text);
    try testing.expectEqualStrings("2026-12-15 10:32:05", parts.comments[1].at);
    try testing.expectEqualStrings("new\none", parts.comments[1].text);
}
