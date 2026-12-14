const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");

/// Top-level names under the project that are never deleted.
const protected_names = [_][]const u8{ ".git", ".localhub" };

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try cli.write(io,
            \\Usage: lh safe-rm <path> [<path>...]
            \\
            \\Safely delete files/directories within the current directory or /tmp.
            \\  - Paths are resolved (.., symlinked parents) before the check
            \\  - A symlink is removed itself; its target is never touched
            \\  - The current directory, its parents, and any .git or .localhub
            \\    (or anything inside them) are never deleted
            \\
        );
        return;
    }

    const cwd_real = std.process.currentPathAlloc(io, allocator) catch |err|
        cli.fail(io, "safe-rm: failed to resolve cwd: {s}", .{@errorName(err)});
    defer allocator.free(cwd_real);

    const tmp_real = Io.Dir.cwd().realPathFileAlloc(io, "/tmp", allocator) catch null;
    defer if (tmp_real) |t| allocator.free(t);

    var failed = false;
    for (args) |arg| {
        processPath(allocator, io, cwd_real, tmp_real, arg) catch |err| {
            printErr(io, "{s}: {s}\n", .{ arg, @errorName(err) });
            failed = true;
        };
    }
    if (failed) std.process.exit(1);
}

fn processPath(allocator: std.mem.Allocator, io: Io, cwd_real: []const u8, tmp_real: ?[]const u8, path: []const u8) !void {
    const target = try resolveTarget(allocator, io, path);
    defer allocator.free(target);

    if (isProtected(target)) return error.ProtectedPath;
    // The current directory and its parents hold the project, even inside /tmp.
    if (std.mem.eql(u8, target, cwd_real) or isUnderDir(cwd_real, target)) return error.ContainsCurrentDirectory;

    const allowed = isUnderDir(target, cwd_real) or
        (if (tmp_real) |t| isUnderDir(target, t) else false);
    if (!allowed) return error.OutsideAllowedDirectories;

    try Io.Dir.cwd().deleteTree(io, target);
    try cli.print(io, "deleted: {s}\n", .{path});
}

/// Resolve the parent directory (following symlinks) and keep the last
/// component as is, so a symlink is judged and deleted as the link itself.
fn resolveTarget(allocator: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    const base = std.fs.path.basename(trimmed);
    if (base.len == 0 or std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) {
        return error.InvalidPath;
    }

    const parent = std.fs.path.dirname(trimmed) orelse ".";
    const parent_real = try Io.Dir.cwd().realPathFileAlloc(io, parent, allocator);
    defer allocator.free(parent_real);

    // Fails with FileNotFound when the target does not exist.
    try Io.Dir.cwd().access(io, trimmed, .{ .follow_symlinks = false });

    return std.fs.path.join(allocator, &.{ parent_real, base });
}

/// Whether path is strictly inside dir.
fn isUnderDir(path: []const u8, dir: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    if (path.len == dir.len) return false;
    if (std.mem.endsWith(u8, dir, "/")) return true;
    return path[dir.len] == '/';
}

/// Whether path is a .git or .localhub directory, or inside one, at any depth
/// (also submodules, and projects reached through ../).
fn isProtected(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |component| {
        for (protected_names) |name| {
            if (std.mem.eql(u8, component, name)) return true;
        }
    }
    return false;
}

fn printErr(io: Io, comptime fmt: []const u8, args: anytype) void {
    cli.printErr(io, "[lh safe-rm] " ++ fmt, args);
}

test isUnderDir {
    try std.testing.expect(isUnderDir("/a/b/c", "/a/b"));
    try std.testing.expect(!isUnderDir("/a/b", "/a/b"));
    try std.testing.expect(!isUnderDir("/a/bc", "/a/b"));
    try std.testing.expect(isUnderDir("/a/b", "/"));
}

test isProtected {
    try std.testing.expect(isProtected("/p/.git"));
    try std.testing.expect(isProtected("/p/.localhub/issues"));
    try std.testing.expect(isProtected("/p/src/.git"));
    try std.testing.expect(!isProtected("/p/.gitignore"));
    try std.testing.expect(!isProtected("/p/my.git/x"));
}
