const std = @import("std");

pub const localhub_dir = ".localhub";

/// Find .localhub/ directory by walking up from cwd.
/// Returns the absolute path to the project root (parent of .localhub/).
/// Caller owns the returned memory.
pub fn findProjectRoot(allocator: std.mem.Allocator) ![]const u8 {
    var dir = try std.fs.cwd().openDir(".", .{});
    defer dir.close();

    // Check current directory first
    if (dir.statFile(localhub_dir)) |stat| {
        if (stat.kind == .directory) {
            return try std.fs.cwd().realpathAlloc(allocator, ".");
        }
    } else |_| {}

    // Walk up
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    var current = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(current);

    while (true) {
        const parent = std.fs.path.dirname(current) orelse
            return error.NotLocalhubProject;

        var parent_dir = std.fs.cwd().openDir(parent, .{}) catch
            return error.NotLocalhubProject;
        defer parent_dir.close();

        if (parent_dir.statFile(localhub_dir)) |stat| {
            if (stat.kind == .directory) {
                const len = @min(parent.len, path_buf.len);
                @memcpy(path_buf[0..len], parent[0..len]);
                return try allocator.dupe(u8, parent);
            }
        } else |_| {}

        if (std.mem.eql(u8, parent, current)) {
            return error.NotLocalhubProject;
        }
        const new_current = try allocator.dupe(u8, parent);
        allocator.free(current);
        current = new_current;
    }
}

/// Build a path under .localhub/ relative to project root.
/// Caller owns the returned memory.
pub fn localhubPath(allocator: std.mem.Allocator, sub_path: []const u8) ![]const u8 {
    const root = try findProjectRoot(allocator);
    defer allocator.free(root);
    return try std.fs.path.join(allocator, &.{ root, localhub_dir, sub_path });
}

/// Build a path under .localhub/ from a known root.
/// Caller owns the returned memory.
pub fn localhubPathFromRoot(allocator: std.mem.Allocator, root: []const u8, sub_path: []const u8) []const u8 {
    return std.fs.path.join(allocator, &.{ root, localhub_dir, sub_path }) catch @panic("OOM");
}
