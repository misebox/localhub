const std = @import("std");
const Io = std.Io;

pub const localhub_dir = ".localhub";
/// Where `lh issue start --worktree` and the runs of commands put worktrees.
pub const worktrees_dir = localhub_dir ++ "/worktrees";
/// A folder that the commands lh runs share, as `$LH_CACHE_DIR`.
pub const cache_dir = localhub_dir ++ "/cache";

/// The directory lh was started in, before enterProjectRoot changed it. Set by main.
/// Relative paths that the user gives are taken from here.
pub var invocation_dir: []const u8 = ".";

/// Where git runs: the directory lh was started in, so that a worktree is the
/// worktree's; the project's root with `--root` and in `lh serve`. Set by main.
pub var git_dir: []const u8 = ".";

/// `path` as the user meant it: relative paths are taken from invocation_dir.
/// Caller owns the result.
pub fn fromInvocation(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) return allocator.dupe(u8, path);
    return std.fs.path.join(allocator, &.{ invocation_dir, path });
}

/// Makes `root`, an absolute path, the current directory and the git_dir: for
/// `--root`, and for `lh serve`, which works on one project at a time.
pub fn enter(io: Io, root: []const u8) !void {
    if (root.len > entered.len) return error.NameTooLong;
    var dir = try Io.Dir.openDirAbsolute(io, root, .{});
    defer dir.close(io);
    try std.process.setCurrentDir(io, dir);
    // Copied: `root` may be freed before the next call.
    @memcpy(entered[0..root.len], root);
    git_dir = entered[0..root.len];
}

var entered: [std.fs.max_path_bytes]u8 = undefined;

/// Find the nearest ancestor of cwd (cwd included) that contains .localhub/.
/// Caller owns the returned path.
pub fn findProjectRoot(allocator: std.mem.Allocator, io: Io) !?[]u8 {
    const cwd = try std.process.currentPathAlloc(io, allocator);
    defer allocator.free(cwd);
    return findProjectRootFrom(allocator, io, cwd);
}

/// Find the nearest ancestor of the absolute path `start` (itself included)
/// that contains .localhub/. Caller owns the returned path.
pub fn findProjectRootFrom(allocator: std.mem.Allocator, io: Io, start: []const u8) !?[]u8 {
    var dir: ?[]const u8 = start;
    while (dir) |d| : (dir = std.fs.path.dirname(d)) {
        var root = Io.Dir.openDirAbsolute(io, d, .{}) catch continue;
        defer root.close(io);
        const stat = root.statFile(io, localhub_dir, .{}) catch continue;
        if (stat.kind == .directory) return try allocator.dupe(u8, d);
    }
    return null;
}

/// Change cwd to the project root, so every relative .localhub/ path resolves there.
pub fn enterProjectRoot(allocator: std.mem.Allocator, io: Io) !bool {
    const root = try findProjectRoot(allocator, io) orelse return false;
    defer allocator.free(root);
    try enterDir(io, root);
    return true;
}

/// Change cwd to the root of the project that has `start`, an absolute path.
pub fn enterProjectRootFrom(allocator: std.mem.Allocator, io: Io, start: []const u8) !bool {
    const root = try findProjectRootFrom(allocator, io, start) orelse return false;
    defer allocator.free(root);
    try enterDir(io, root);
    return true;
}

fn enterDir(io: Io, root: []const u8) !void {
    var dir = try Io.Dir.openDirAbsolute(io, root, .{});
    defer dir.close(io);
    try std.process.setCurrentDir(io, dir);
}
