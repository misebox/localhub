//! The policy of the project: Markdown with the rules for all its work.

const std = @import("std");
const files = @import("files.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const path = paths.localhub_dir ++ "/policy.md";
const lock_path = paths.localhub_dir ++ "/tmp/policy.lock";
/// Agents read all of it each time they start.
pub const max_size = 64 << 10;

/// Empty if there is none.
pub fn read(arena: Allocator, io: Io) ![]const u8 {
    return try files.readOptional(io, arena, path, 1 << 20) orelse "";
}

/// Changes with the text.
pub fn revisionOf(text: []const u8) [16]u8 {
    var revision: [16]u8 = undefined;
    _ = std.fmt.bufPrint(&revision, "{x:0>16}", .{std.hash.Wyhash.hash(0, text)}) catch unreachable;
    return revision;
}

/// Replaces the text. False if it is no longer the one with the revision `seen`.
pub fn write(arena: Allocator, io: Io, text: []const u8, seen: ?[]const u8) !bool {
    var lock: lock_mod.Lock = try .acquire(io, lock_path);
    defer lock.release();
    if (seen) |revision| {
        if (!std.mem.eql(u8, revision, &revisionOf(try read(arena, io)))) return false;
    }
    const trimmed = std.mem.trim(u8, text, "\r\n");
    const end = if (trimmed.len > 0) "\n" else "";
    try files.writeAtomic(io, path, try std.mem.concat(arena, u8, &.{ trimmed, end }));
    return true;
}
