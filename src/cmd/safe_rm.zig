const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const paths = @import("../lib/paths.zig");

/// Top-level names under the project that are never deleted.
const protected_names = [_][]const u8{ ".git", ".localhub" };

pub const usage =
    \\Usage: lh hook safe-rm <path> [<path>...]
    \\
    \\Safely delete files/directories within the current directory or /tmp.
    \\  - Each path is judged as an absolute path, after resolving ., .. and
    \\    symlinked parents; the resolved path is printed when deleted
    \\  - A symlink is removed itself; its target is never touched
    \\  - The current directory, its parents, and any .git or .localhub
    \\    (or anything inside them) are never deleted, except the files inside
    \\    a worktree in .localhub/worktrees/
    \\
;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);

    const cwd_real = std.process.currentPathAlloc(io, allocator) catch |err|
        cli.fail(io, "safe-rm: failed to resolve cwd: {s}", .{@errorName(err)});
    defer allocator.free(cwd_real);

    const tmp_real = Io.Dir.cwd().realPathFileAlloc(io, "/tmp", allocator) catch null;
    defer if (tmp_real) |t| allocator.free(t);

    var failed = false;
    for (args) |arg| {
        processPath(allocator, io, cwd_real, tmp_real, arg) catch |err| {
            // A refusal has already been printed with its reason.
            if (err != error.Refused) printErr(io, "{s}: {s}\n", .{ arg, @errorName(err) });
            failed = true;
        };
    }
    if (failed) std.process.exit(1);
}

fn processPath(allocator: std.mem.Allocator, io: Io, cwd_real: []const u8, tmp_real: ?[]const u8, path: []const u8) !void {
    const target = try resolveTarget(allocator, io, path);
    defer allocator.free(target);

    if (refusal(target, cwd_real, tmp_real)) |reason| {
        printErr(io, "refused: {s} (resolved: {s}): {s}\n", .{ path, target, reason });
        return error.Refused;
    }
    try Io.Dir.cwd().deleteTree(io, target);
    try cli.print(io, "deleted: {s}\n", .{target});
}

/// The absolute path to judge and delete. `.`, `..` and symlinked parents are
/// resolved; a last component that is a symlink is kept, so the link itself
/// is judged and deleted, never its target.
fn resolveTarget(allocator: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0) return error.InvalidPath; // "" or "/"
    const base = std.fs.path.basename(trimmed);
    if (std.mem.eql(u8, base, ".") or std.mem.eql(u8, base, "..")) {
        // "sub/x/.." names a directory, not a link: resolve all of it.
        const real = try Io.Dir.cwd().realPathFileAlloc(io, trimmed, allocator);
        defer allocator.free(real);
        return allocator.dupe(u8, real);
    }

    const parent = std.fs.path.dirname(trimmed) orelse ".";
    const parent_real = try Io.Dir.cwd().realPathFileAlloc(io, parent, allocator);
    defer allocator.free(parent_real);

    // Fails with FileNotFound when the target does not exist.
    try Io.Dir.cwd().access(io, trimmed, .{ .follow_symlinks = false });

    return std.fs.path.join(allocator, &.{ parent_real, base });
}

/// Why the resolved absolute `target` must not be deleted, or null if it may.
fn refusal(target: []const u8, cwd_real: []const u8, tmp_real: ?[]const u8) ?[]const u8 {
    if (isProtected(target)) return ".git and .localhub are never deleted";
    // The current directory and its parents hold the project, even inside /tmp.
    if (std.mem.eql(u8, target, cwd_real) or isUnderDir(cwd_real, target)) {
        return "it is the current directory or contains it";
    }
    const allowed = isUnderDir(target, cwd_real) or
        (if (tmp_real) |t| isUnderDir(target, t) else false);
    if (!allowed) return "outside the current directory and /tmp";
    return null;
}

test refusal {
    const cwd = "/home/u/proj";
    const tmp = "/private/tmp";
    try std.testing.expect(refusal("/home/u/proj/build", cwd, tmp) == null);
    try std.testing.expect(refusal("/private/tmp/x", cwd, tmp) == null);
    try std.testing.expect(refusal("/home/u/proj", cwd, tmp) != null);
    try std.testing.expect(refusal("/home/u", cwd, tmp) != null);
    try std.testing.expect(refusal("/home/u/other", cwd, tmp) != null);
    try std.testing.expect(refusal("/private/tmp", cwd, tmp) != null);
    try std.testing.expect(refusal("/home/u/proj/.git", cwd, tmp) != null);
    try std.testing.expect(refusal("/home/u/proj/sub/.localhub/x", cwd, tmp) != null);
    // A project under /tmp: itself and its parents are refused, its files are not.
    const tmp_cwd = "/private/tmp/work/p1";
    try std.testing.expect(refusal("/private/tmp/work/p1", tmp_cwd, tmp) != null);
    try std.testing.expect(refusal("/private/tmp/work", tmp_cwd, tmp) != null);
    try std.testing.expect(refusal("/private/tmp/work/p1/build", tmp_cwd, tmp) == null);
}

/// Whether path is strictly inside dir.
fn isUnderDir(path: []const u8, dir: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    if (path.len == dir.len) return false;
    if (std.mem.endsWith(u8, dir, "/")) return true;
    return path[dir.len] == '/';
}

/// Whether path is a .git or .localhub directory, or inside one, at any depth
/// (also submodules, and projects reached through ../). Files inside a worktree
/// in .localhub/worktrees/ are not, unless they are in its own .git.
fn isProtected(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |component| {
        if (std.mem.eql(u8, component, paths.localhub_dir) and isInWorktree(it)) {
            _ = it.next();
            _ = it.next();
            continue;
        }
        for (protected_names) |name| {
            if (std.mem.eql(u8, component, name)) return true;
        }
    }
    return false;
}

/// Whether the rest of a path after .localhub is worktrees/<name>/<something>.
fn isInWorktree(rest: std.mem.SplitIterator(u8, .scalar)) bool {
    var it = rest;
    const dir = it.next() orelse return false;
    const name = it.next() orelse return false;
    const inside = it.next() orelse return false;
    return std.mem.eql(u8, dir, std.fs.path.basename(paths.worktrees_dir)) and name.len > 0 and inside.len > 0;
}

fn printErr(io: Io, comptime fmt: []const u8, args: anytype) void {
    cli.printErr(io, "[lh hook safe-rm] " ++ fmt, args);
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
    try std.testing.expect(!isProtected("/p/.localhub/worktrees/w/build"));
    try std.testing.expect(isProtected("/p/.localhub/worktrees/w"));
    try std.testing.expect(isProtected("/p/.localhub/worktrees"));
    try std.testing.expect(isProtected("/p/.localhub/worktrees/w/.git"));
    try std.testing.expect(isProtected("/p/.localhub/worktrees/w/sub/.localhub/x"));
    try std.testing.expect(isProtected("/p/.localhub/files/w/x"));
}
