//! The policy of the project: Markdown with the rules for all its work.

const std = @import("std");
const paths = @import("paths.zig");
const text_file = @import("text_file.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const path = paths.localhub_dir ++ "/policy.md";
const file: text_file.TextFile = .{ .path = path, .lock_path = paths.localhub_dir ++ "/tmp/policy.lock" };
/// Agents read all of it each time they start.
pub const max_size = 64 << 10;

pub const revisionOf = text_file.revisionOf;

/// Empty if there is none.
pub fn read(arena: Allocator, io: Io) ![]const u8 {
    return file.read(arena, io);
}

/// Replaces the text. False if it is no longer the one with the revision `seen`.
pub fn write(arena: Allocator, io: Io, text: []const u8, seen: ?[]const u8) !bool {
    return file.write(arena, io, text, seen);
}
