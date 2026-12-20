//! `lh run clean` and POST /api/projects/<name>/clean: removes the files git
//! ignores from the run worktrees that no job uses, and empties `.localhub/cache/`.
//! docs/design.md, "片付け".

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const App = @import("app.zig").App;
const db_mod = @import("db.zig");
const disk_usage = @import("disk_usage.zig");
const git = @import("git.zig");
const Lock = @import("lock.zig").Lock;
const paths = @import("paths.zig");
const running = @import("running.zig");

const jobs = db_mod.jobs;

pub const Body = struct { cache: bool = false };

/// What `run` cleans. It holds the project's lock, so no job starts until
/// `release`. Its paths are absolute: `run` does not need the current folder.
pub const Plan = struct {
    lock: Lock,
    root: []const u8,
    /// The idle run worktrees, and the cache if it is asked for and idle.
    targets: []const []const u8,
    /// What a job uses, from the root.
    busy: []const []const u8,

    pub fn release(picked: *Plan) void {
        picked.lock.release();
    }
};

pub const Cleaned = struct {
    /// `.localhub/worktrees/run-1`, `.localhub/cache`
    path: []const u8,
    freed_bytes: u64,
};

pub const Failed = struct { path: []const u8, problem: []const u8 };

pub const Result = struct {
    cleaned: []const Cleaned,
    /// What a job uses, left as it is.
    busy: []const []const u8,
    failed: []const Failed,
    freed_bytes: u64,
};

/// Takes the lock and picks what to clean: each run worktree that no job waits
/// for or runs in, and the cache if `with_cache` and no job waits or runs.
pub fn plan(app: *App, with_cache: bool) !Plan {
    try running.refreshStale(app);
    const arena = app.arena;
    const root = try std.process.currentPathAlloc(app.io, arena);
    var targets: std.ArrayList([]const u8) = .empty;
    var busy: std.ArrayList([]const u8) = .empty;
    try app.begin();
    errdefer app.releaseLock();
    const busy_worktrees = try jobs.listBusyWorktrees(&app.db, arena);
    for (try listRunWorktrees(app)) |name| {
        const path = try std.fs.path.join(arena, &.{ root, paths.worktrees_dir, name });
        if (running.isBusy(busy_worktrees, path)) try busy.append(arena, relative(root, path)) else try targets.append(arena, path);
    }
    if (with_cache) {
        if ((try jobs.listActive(&app.db, arena)).len > 0) {
            try busy.append(arena, paths.cache_dir);
        } else try targets.append(arena, try std.fs.path.join(arena, &.{ root, paths.cache_dir }));
    }
    try app.db.commit();
    // The lock goes to the plan, to be let go after `run`.
    const lock = app.lock orelse unreachable;
    app.lock = null;
    return .{ .lock = lock, .root = root, .targets = targets.items, .busy = busy.items };
}

/// Cleans what `plan` picked: `git clean -fdX` in a worktree, which removes only
/// what git ignores; the cache is emptied.
pub fn run(arena: Allocator, io: Io, picked: Plan) !Result {
    var cleaned: std.ArrayList(Cleaned) = .empty;
    var failed: std.ArrayList(Failed) = .empty;
    var freed: u64 = 0;
    const cache = try std.fs.path.join(arena, &.{ picked.root, paths.cache_dir });
    for (picked.targets) |path| {
        const shown = relative(picked.root, path);
        const before = disk_usage.bytesIn(arena, io, .cwd(), path);
        const problem = if (std.mem.eql(u8, path, cache)) try emptyCache(arena, io, path) else try gitClean(arena, io, path);
        if (problem) |text| {
            try failed.append(arena, .{ .path = shown, .problem = text });
            continue;
        }
        const bytes = before -| disk_usage.bytesIn(arena, io, .cwd(), path);
        try cleaned.append(arena, .{ .path = shown, .freed_bytes = bytes });
        freed += bytes;
    }
    return .{ .cleaned = cleaned.items, .busy = picked.busy, .failed = failed.items, .freed_bytes = freed };
}

fn relative(root: []const u8, path: []const u8) []const u8 {
    return path[root.len + 1 ..];
}

/// Why it failed, or null.
fn gitClean(arena: Allocator, io: Io, worktree: []const u8) !?[]const u8 {
    const result = try git.runIn(arena, io, worktree, &.{ "clean", "-fdX", "--quiet" });
    if (result.success()) return null;
    return try std.fmt.allocPrint(arena, "git clean failed: {s}", .{std.mem.trim(u8, result.stderr, " \r\n")});
}

/// Deletes what is in the cache folder. Links in it are deleted, not followed.
/// Why it failed, or null.
fn emptyCache(arena: Allocator, io: Io, path: []const u8) !?[]const u8 {
    var dir = Io.Dir.openDirAbsolute(io, path, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return try std.fmt.allocPrint(arena, "cannot open it: {t}", .{err}),
    };
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next(io)) |entry| try names.append(arena, try arena.dupe(u8, entry.name));
    for (names.items) |name| dir.deleteTree(io, name) catch |err| {
        return try std.fmt.allocPrint(arena, "cannot delete {s}: {t}", .{ name, err });
    };
    return null;
}

/// The names of the run worktrees, `run-1` first.
fn listRunWorktrees(app: *App) ![]const []const u8 {
    var dir = Io.Dir.cwd().openDir(app.io, paths.worktrees_dir, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer dir.close(app.io);
    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next(app.io)) |entry| {
        if (entry.kind != .directory or runNumber(entry.name) == null) continue;
        // Without it, git would work on the repository around it.
        const dot_git = try std.fs.path.join(app.arena, &.{ entry.name, ".git" });
        _ = dir.statFile(app.io, dot_git, .{ .follow_symlinks = false }) catch continue;
        try names.append(app.arena, try app.arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, byNumber);
    return names.items;
}

fn byNumber(_: void, a: []const u8, b: []const u8) bool {
    return (runNumber(a) orelse 0) < (runNumber(b) orelse 0);
}

/// N of `run-N`; null for other names.
fn runNumber(name: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, name, running.worktree_prefix)) return null;
    const digits = name[running.worktree_prefix.len..];
    for (digits) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, digits, 10) catch null;
}

test runNumber {
    try std.testing.expectEqual(@as(?u32, 2), runNumber("run-2"));
    try std.testing.expectEqual(@as(?u32, null), runNumber("run-"));
    try std.testing.expectEqual(@as(?u32, null), runNumber("run-2x"));
    try std.testing.expectEqual(@as(?u32, null), runNumber("issue-3-run-2"));
}
