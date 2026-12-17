//! The learned patterns of `lh memory`, one JSON object per line.

const std = @import("std");
const files = @import("files.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const path = paths.localhub_dir ++ "/memory/patterns.jsonl";
const max_file_size = 16 << 20;

pub const Pattern = struct {
    id: []const u8,
    context: []const u8,
    pattern: []const u8,
    /// The day it was added, "2026-01-31".
    ts: []const u8,
};

/// The whole file; empty if there is none. Caller owns the result.
pub fn read(allocator: Allocator, io: Io) ![]u8 {
    return try files.readOptional(io, allocator, path, max_file_size) orelse try allocator.dupe(u8, "");
}

/// The patterns in `content`, oldest first. Lines that are not patterns are left out.
pub fn parse(arena: Allocator, content: []const u8) ![]Pattern {
    var patterns: std.ArrayList(Pattern) = .empty;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const pattern = std.json.parseFromSliceLeaky(Pattern, arena, line, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        try patterns.append(arena, pattern);
    }
    return patterns.items;
}

test parse {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const patterns = try parse(arena.allocator(),
        \\{"id":"p001","context":"zig","pattern":"use \"quotes\"","ts":"2026-01-31"}
        \\not json
        \\{"id":"p002"}
        \\
    );
    try std.testing.expectEqual(1, patterns.len);
    try std.testing.expectEqualStrings("use \"quotes\"", patterns[0].pattern);
}
