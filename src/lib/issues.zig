const std = @import("std");
const Io = std.Io;
const ids = @import("ids.zig");
const paths = @import("paths.zig");

pub const open_dir = paths.localhub_dir ++ "/issues/open";
pub const blocked_dir = paths.localhub_dir ++ "/issues/blocked";
pub const closed_dir = paths.localhub_dir ++ "/issues/closed";

/// Find an issue file in open/, blocked/ or closed/. Caller owns the returned path.
pub fn find(allocator: std.mem.Allocator, io: Io, id_text: []const u8) !?[]u8 {
    for ([_][]const u8{ open_dir, blocked_dir, closed_dir }) |dir| {
        if (try findIn(allocator, io, dir, id_text)) |path| return path;
    }
    return null;
}

/// Find an issue file in one directory. Caller owns the returned path.
pub fn findIn(allocator: std.mem.Allocator, io: Io, dir_path: []const u8, id_text: []const u8) !?[]u8 {
    var buf: ids.Buf = undefined;
    const padded = try ids.normalize(&buf, id_text);

    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind == .file and ids.nameMatches(entry.name, padded)) {
            return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
        }
    }
    return null;
}
