//! Commits read from git, and the table the pages list them in.

const std = @import("std");
const Io = std.Io;
const date = @import("date.zig");
const git = @import("git.zig");
const html = @import("html.zig");

pub const Commit = struct {
    hash: []const u8,
    short: []const u8,
    /// Seconds since the epoch.
    time: i64,
    author: []const u8,
    parents: []const u8,
    subject: []const u8,
};

const format = "--format=%H%x00%h%x00%ct%x00%an%x00%P%x00%s";

/// The commits of `range` ("<hash>" or "<hash>..<hash>"), newest first.
/// Empty if git does not know it.
pub fn log(arena: std.mem.Allocator, io: Io, range: []const u8, skip: usize, limit: usize) ![]const Commit {
    return logArgs(arena, io, &.{
        try std.fmt.allocPrint(arena, "--skip={d}", .{skip}),
        try std.fmt.allocPrint(arena, "-n{d}", .{limit}),
        "--end-of-options",
        range,
    });
}

/// The commits that `git log <args>` lists. Empty if git does not know a commit in it.
pub fn logArgs(arena: std.mem.Allocator, io: Io, args: []const []const u8) ![]const Commit {
    const out = git.runOrFail(arena, io, try std.mem.concat(arena, []const u8, &.{
        &.{ "log", "--no-show-signature", "--no-color", format }, args, &.{"--"},
    })) catch return &.{};
    return parse(arena, out);
}

fn parse(arena: std.mem.Allocator, out: []const u8) ![]const Commit {
    var list: std.ArrayList(Commit) = .empty;
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, 0);
        const hash = f.first();
        if (hash.len == 0) continue;
        try list.append(arena, .{
            .hash = hash,
            .short = f.next() orelse continue,
            .time = std.fmt.parseInt(i64, f.next() orelse continue, 10) catch continue,
            .author = f.next() orelse continue,
            .parents = f.next() orelse continue,
            .subject = f.next() orelse continue,
        });
    }
    return list.items;
}

/// How many commits `range` has.
pub fn count(arena: std.mem.Allocator, io: Io, range: []const u8) usize {
    const out = git.runOrFail(arena, io, &.{ "rev-list", "--count", "--end-of-options", range, "--" }) catch return 0;
    return std.fmt.parseInt(usize, std.mem.trim(u8, out, " \r\n"), 10) catch 0;
}

/// The commits as a table; each links to its page, "/commit/<hash>".
pub fn writeTable(arena: std.mem.Allocator, w: *Io.Writer, io: Io, list: []const Commit) !void {
    try w.writeAll("<table class=\"list commits\">\n");
    for (list) |c| {
        try w.print("<tr class=\"r\"><td><a href=\"/commit/{s}\">{s}</a></td><td>", .{ c.hash, c.short });
        try html.escaped(w, c.subject);
        try w.writeAll("</td><td>");
        try html.escaped(w, c.author);
        try w.print("</td><td>{s}</td></tr>\n", .{&date.minute(arena, io, c.time)});
    }
    try w.writeAll("</table>\n");
}

test parse {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const list = try parse(arena_state.allocator(), "aaaa\x00aa\x0012\x00A B\x00bbbb cccc\x00Merge x\nbbbb\x00bb\x0011\x00A B\x00\x00\n");
    try std.testing.expectEqual(2, list.len);
    try std.testing.expectEqualStrings("bbbb cccc", list[0].parents);
    try std.testing.expectEqualStrings("Merge x", list[0].subject);
    try std.testing.expectEqual(11, list[1].time);
    try std.testing.expectEqualStrings("", list[1].subject);
}
