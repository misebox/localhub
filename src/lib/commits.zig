//! Commits read from git.

const std = @import("std");
const git = @import("git.zig");

const Allocator = std.mem.Allocator;

pub const Commit = struct {
    hash: []const u8,
    /// Seconds since the epoch.
    time: i64,
    subject: []const u8,
    /// Whether it has two or more parents.
    is_merge: bool,
};

const format = "--format=%H%x00%ct%x00%P%x00%s";

/// The commits that `git log <args> -- <paths>` lists. Empty if git does not know
/// a commit in it.
pub fn log(arena: Allocator, io: std.Io, args: []const []const u8, paths: []const []const u8) ![]const Commit {
    const output = git.runOrFail(arena, io, try std.mem.concat(arena, []const u8, &.{
        &.{ "log", "--no-show-signature", "--no-color", format }, args, &.{"--"}, paths,
    })) catch |err| switch (err) {
        error.GitCommandFailed => return &.{},
        else => return err,
    };
    return parse(arena, output);
}

fn parse(arena: Allocator, output: []const u8) ![]const Commit {
    var list: std.ArrayList(Commit) = .empty;
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, 0);
        const hash = fields.first();
        const time = std.fmt.parseInt(i64, fields.next() orelse continue, 10) catch continue;
        const parents = fields.next() orelse continue;
        try list.append(arena, .{
            .hash = hash,
            .time = time,
            .subject = fields.next() orelse continue,
            .is_merge = isMerge(parents),
        });
    }
    return list.items;
}

/// Whether `parents`, hashes split by spaces as git prints them, name two or more.
pub fn isMerge(parents: []const u8) bool {
    return std.mem.indexOfScalar(u8, std.mem.trim(u8, parents, " "), ' ') != null;
}

test parse {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const list = try parse(arena.allocator(), "aaaa\x0012\x00p1 p2\x00Merge x\nbbbb\x0011\x00p1\x00\ncccc\x0010\x00\x00Root\n");
    try std.testing.expectEqual(3, list.len);
    try std.testing.expectEqualStrings("aaaa", list[0].hash);
    try std.testing.expectEqualStrings("Merge x", list[0].subject);
    try std.testing.expect(list[0].is_merge);
    try std.testing.expectEqual(11, list[1].time);
    try std.testing.expectEqualStrings("", list[1].subject);
    try std.testing.expect(!list[1].is_merge);
    try std.testing.expect(!list[2].is_merge);
}
