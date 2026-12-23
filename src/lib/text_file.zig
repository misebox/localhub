//! A Markdown file in .localhub/ that is read and replaced as a whole, such as the policy.

const std = @import("std");
const files = @import("files.zig");
const lock_mod = @import("lock.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const TextFile = struct {
    path: []const u8,
    lock_path: []const u8,
    /// The text when there is no file.
    missing: []const u8 = "",

    pub fn read(file: TextFile, arena: Allocator, io: Io) ![]const u8 {
        return try files.readOptional(io, arena, file.path, 1 << 20) orelse file.missing;
    }

    /// Replaces the text. False if it is no longer the one with the revision `seen`.
    pub fn write(file: TextFile, arena: Allocator, io: Io, text: []const u8, seen: ?[]const u8) !bool {
        var lock: lock_mod.Lock = try .acquire(io, file.lock_path);
        defer lock.release();
        if (seen) |revision| {
            if (!std.mem.eql(u8, revision, &revisionOf(try file.read(arena, io)))) return false;
        }
        if (std.fs.path.dirname(file.path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
        const trimmed = std.mem.trim(u8, text, "\r\n");
        const end = if (trimmed.len > 0) "\n" else "";
        try files.writeAtomic(io, file.path, try std.mem.concat(arena, u8, &.{ trimmed, end }));
        return true;
    }
};

/// Changes with the text.
pub fn revisionOf(text: []const u8) [16]u8 {
    var revision: [16]u8 = undefined;
    _ = std.fmt.bufPrint(&revision, "{x:0>16}", .{std.hash.Wyhash.hash(0, text)}) catch unreachable;
    return revision;
}
