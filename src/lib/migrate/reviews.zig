//! Reads the reviews that older versions of lh kept in `.localhub/reviews/`.

const std = @import("std");
const files = @import("../files.zig");
const paths = @import("../paths.zig");
const frontmatterField = @import("issues.zig").frontmatterField;

const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;

pub const dir = paths.localhub_dir ++ "/reviews";

pub const Review = struct {
    /// Its directory, such as "active/001".
    place: []const u8 = "",
    id: []const u8,
    /// approve, request-changes or cancelled.
    verdict: ?[]const u8 = null,
    /// Such as "001".
    issues: []const []const u8 = &.{},
    /// Null in old reviews, like `head`.
    branch: ?[]const u8 = null,
    /// The commit that was reviewed.
    head: ?[]const u8 = null,
    base: ?[]const u8 = null,
    /// Local date.
    created: ?[]const u8 = null,
    /// The merge commit.
    merged: ?[]const u8 = null,
    /// When a file of it last changed, in seconds since the epoch.
    updated: i64 = 0,
    findings: []const Finding = &.{},
};

pub const Finding = struct {
    perspective: []const u8,
    /// Null if it is about the whole change.
    path: ?[]const u8 = null,
    line: ?u32 = null,
    text: []const u8 = "",
    /// Local date.
    resolved_at: ?[]const u8 = null,
    replies: []const Reply = &.{},
};

pub const Reply = struct {
    /// "security.2": the perspective and the place in its file, from 1.
    finding: []const u8,
    /// Local time.
    at: []const u8,
    text: []const u8,
};

/// All reviews in the order of their numbers.
pub fn loadAll(arena: Allocator, io: std.Io) ![]Review {
    var list: std.ArrayList(Review) = .empty;
    for ([_][]const u8{ "active", "done" }) |state| {
        var parent = Dir.cwd().openDir(io, try std.fs.path.join(arena, &.{ dir, state }), .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer parent.close(io);
        var entries = parent.iterate();
        while (try entries.next(io)) |entry| {
            if (entry.kind != .directory) continue;
            try list.append(arena, try load(arena, io, try std.fs.path.join(arena, &.{ state, entry.name })));
        }
    }
    std.mem.sort(Review, list.items, {}, struct {
        fn isBefore(_: void, a: Review, b: Review) bool {
            return number(a) < number(b);
        }
        fn number(review: Review) u32 {
            return std.fmt.parseInt(u32, review.id, 10) catch 0;
        }
    }.isBefore);
    return list.items;
}

fn load(arena: Allocator, io: std.Io, place: []const u8) !Review {
    const full_path = try std.fs.path.join(arena, &.{ dir, place });
    var review_dir = try Dir.cwd().openDir(io, full_path, .{ .iterate = true });
    defer review_dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var updated: i64 = 0;
    var entries = review_dir.iterate();
    while (try entries.next(io)) |entry| {
        if (entry.kind != .file) continue;
        updated = @max(updated, (try review_dir.statFile(io, entry.name, .{})).mtime.toSeconds());
        if (std.mem.endsWith(u8, entry.name, ".md")) try names.append(arena, try arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn isBefore(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.isBefore);

    const resolved = try readText(arena, io, full_path, "resolved");
    const replies = try parseReplies(arena, try readText(arena, io, full_path, "replies"));
    var verdict: ?[]const u8 = null;
    var findings: std.ArrayList(Finding) = .empty;
    for (names.items) |name| {
        const content = try readText(arena, io, full_path, name);
        if (std.mem.eql(u8, name, "summary.md")) {
            verdict = frontmatterField(content, "verdict");
            continue;
        }
        const perspective = frontmatterField(content, "perspective") orelse std.fs.path.stem(name);
        const added = try parseFindings(arena, perspective, content);
        for (added, 1..) |*finding, n| {
            const id = try std.fmt.allocPrint(arena, "{s}.{d}", .{ perspective, n });
            finding.resolved_at = findResolution(resolved, id);
            finding.replies = try repliesTo(arena, replies, id);
        }
        try findings.appendSlice(arena, added);
    }

    const info = try readText(arena, io, full_path, "info");
    var issues: std.ArrayList([]const u8) = .empty;
    var ids = std.mem.tokenizeScalar(u8, frontmatterField(info, "issue") orelse "", ' ');
    while (ids.next()) |id| try issues.append(arena, id);
    return .{
        .place = place,
        .id = std.fs.path.basename(place),
        .verdict = verdict,
        .issues = issues.items,
        .branch = filledField(info, "branch"),
        .head = filledField(info, "head"),
        .base = filledField(info, "base"),
        .created = filledField(info, "created"),
        .merged = filledField(info, "merged"),
        .updated = updated,
        .findings = findings.items,
    };
}

fn readText(arena: Allocator, io: std.Io, review_dir: []const u8, name: []const u8) ![]const u8 {
    return try files.readOptional(io, arena, try std.fs.path.join(arena, &.{ review_dir, name }), 16 << 20) orelse "";
}

fn filledField(info: []const u8, field: []const u8) ?[]const u8 {
    const value = frontmatterField(info, field) orelse return null;
    return if (value.len > 0) value else null;
}

/// The date in "<finding>\t<date>\t<review>".
fn findResolution(text: []const u8, id: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        if (std.mem.eql(u8, fields.first(), id)) return fields.next() orelse "";
    }
    return null;
}

/// Each reply is "### <finding> <date> <time>", a blank line and the text.
fn parseReplies(arena: Allocator, content: []const u8) ![]const Reply {
    var list: std.ArrayList(Reply) = .empty;
    var sections = std.mem.splitSequence(u8, content, "\n### ");
    while (sections.next()) |raw| {
        const section = if (std.mem.startsWith(u8, raw, "### ")) raw["### ".len..] else raw;
        const end = std.mem.findScalar(u8, section, '\n') orelse section.len;
        const space = std.mem.findScalar(u8, section[0..end], ' ') orelse continue;
        try list.append(arena, .{ .finding = section[0..space], .at = trim(section[space..end]), .text = trim(section[end..]) });
    }
    return list.items;
}

fn repliesTo(arena: Allocator, all: []const Reply, id: []const u8) ![]const Reply {
    var list: std.ArrayList(Reply) = .empty;
    for (all) |reply| if (std.mem.eql(u8, reply.finding, id)) try list.append(arena, reply);
    return list.items;
}

/// Each finding starts with "### src/x.zig:42", "### src/x.zig" or "### (general)".
/// Text before the first of them is one finding per paragraph.
fn parseFindings(arena: Allocator, perspective: []const u8, content: []const u8) ![]Finding {
    const marker = "\n## Findings\n";
    const start = std.mem.find(u8, content, marker) orelse return &.{};
    var list: std.ArrayList(Finding) = .empty;
    // Starts with a newline, so that a heading on the first line is found too.
    var sections = std.mem.splitSequence(u8, content[start + marker.len - 1 ..], "\n### ");
    var paragraphs = std.mem.splitSequence(u8, sections.first(), "\n\n");
    while (paragraphs.next()) |paragraph| {
        const text = trim(paragraph);
        if (text.len > 0) try list.append(arena, .{ .perspective = perspective, .text = text });
    }
    while (sections.next()) |section| {
        const end = std.mem.findScalar(u8, section, '\n') orelse section.len;
        var finding: Finding = .{ .perspective = perspective, .text = trim(section[end..]) };
        const place = trim(section[0..end]);
        if (!std.mem.eql(u8, place, "(general)")) {
            const colon = std.mem.findScalarLast(u8, place, ':');
            finding.line = if (colon) |i| std.fmt.parseInt(u32, place[i + 1 ..], 10) catch null else null;
            finding.path = if (finding.line != null) place[0 .. colon orelse place.len] else place;
        }
        try list.append(arena, finding);
    }
    return list.items;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r\n");
}

const testing = std.testing;

test parseFindings {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const found = try parseFindings(arena.allocator(), "security", "# x\n\n## Findings\n\nOne\n\nTwo\n\n### src/a.zig:12\n\nUnchecked\nsecond line\n\n### (general)\n\nNo tests\n\n### README.md\n\nTypo\n\n");
    const expected = [_]Finding{
        .{ .perspective = "security", .text = "One" },
        .{ .perspective = "security", .text = "Two" },
        .{ .perspective = "security", .path = "src/a.zig", .line = 12, .text = "Unchecked\nsecond line" },
        .{ .perspective = "security", .text = "No tests" },
        .{ .perspective = "security", .path = "README.md", .text = "Typo" },
    };
    try testing.expectEqualDeep(@as([]const Finding, &expected), found);
    const first = try parseFindings(arena.allocator(), "style", "x\n## Findings\n### a.txt\n\nx");
    try testing.expectEqualStrings("a.txt", first[0].path orelse "");
}

test "replies and resolutions belong to a finding" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const all = try parseReplies(arena.allocator(), "### security.1 2026-12-15 10:00:00\n\nWon't fix:\nit is internal.\n\n### style.2 2026-12-15 10:01:00\n\nDone\n");
    const own = try repliesTo(arena.allocator(), all, "security.1");
    try testing.expectEqual(1, own.len);
    try testing.expectEqualStrings("2026-12-15 10:00:00", own[0].at);
    try testing.expectEqualStrings("Won't fix:\nit is internal.", own[0].text);
    try testing.expectEqualStrings("2026-12-15", findResolution("security.1\t2026-12-15\t002\n", "security.1") orelse "");
    try testing.expectEqual(null, findResolution("security.1\t2026-12-15\t002\n", "security"));
}
