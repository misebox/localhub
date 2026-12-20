//! `lh run clean` and POST /api/projects/<name>/clean: removes the files git
//! ignores from the run worktrees that no job uses, and empties `.localhub/cache/`.
//! docs/design.md, "片付け".

const std = @import("std");
const Io = std.Io;
const App = @import("app.zig").App;
const db_mod = @import("db.zig");
const disk_usage = @import("disk_usage.zig");
const git = @import("git.zig");
const paths = @import("paths.zig");
const running = @import("running.zig");

const jobs = db_mod.jobs;

pub const Cleaned = struct {
    /// `.localhub/worktrees/run-1`, `.localhub/cache`
    path: []const u8,
    freed_bytes: u64,
};

pub const Result = struct {
    cleaned: []const Cleaned,
    /// What a job uses, left as it is.
    busy: []const []const u8,
    freed_bytes: u64,
};

const Target = union(enum) {
    /// The absolute path of a run worktree.
    worktree: []const u8,
    cache,
};

/// Cleans each idle run worktree, and the cache if `with_cache`.
pub fn clean(app: *App, with_cache: bool) !Result {
    try running.refreshStale(app);
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    var cleaned: std.ArrayList(Cleaned) = .empty;
    var busy: std.ArrayList([]const u8) = .empty;
    var freed: u64 = 0;
    var targets: std.ArrayList(Target) = .empty;
    for (try listRunWorktrees(app)) |name| {
        try targets.append(app.arena, .{ .worktree = try std.fs.path.join(app.arena, &.{ root, paths.worktrees_dir, name }) });
    }
    if (with_cache) try targets.append(app.arena, .cache);
    for (targets.items) |target| {
        const path = switch (target) {
            .worktree => |absolute| absolute[root.len + 1 ..],
            .cache => paths.cache_dir,
        };
        const before = disk_usage.bytesIn(app.gpa, app.io, .cwd(), path);
        if (!try cleanIfIdle(app, target)) {
            try busy.append(app.arena, path);
            continue;
        }
        const bytes = before -| disk_usage.bytesIn(app.gpa, app.io, .cwd(), path);
        try cleaned.append(app.arena, .{ .path = path, .freed_bytes = bytes });
        freed += bytes;
    }
    return .{ .cleaned = cleaned.items, .busy = busy.items, .freed_bytes = freed };
}

/// Cleans `target` unless a job uses it: a worktree, if a job waits for it or
/// runs in it; the cache, if any job waits or runs. It holds the lock, so no job
/// starts meanwhile. False if it is busy.
fn cleanIfIdle(app: *App, target: Target) !bool {
    try app.begin();
    const is_busy = switch (target) {
        .worktree => |absolute| running.isBusy(try jobs.listBusyWorktrees(&app.db, app.arena), absolute),
        .cache => (try jobs.listActive(&app.db, app.arena)).len > 0,
    };
    if (!is_busy) switch (target) {
        .worktree => |absolute| {
            // -X: only what git ignores; tracked files and others stay.
            const result = try git.runIn(app.arena, app.io, absolute, &.{ "clean", "-fdX", "--quiet" });
            if (!result.success()) return app.db.refuse(error.InvalidState, "git clean failed in {s}: {s}", .{
                absolute, std.mem.trim(u8, result.stderr, " \r\n"),
            });
        },
        .cache => try emptyCache(app),
    };
    try app.commit();
    return !is_busy;
}

/// Deletes what is in `.localhub/cache/`. Links in it are deleted, not followed.
fn emptyCache(app: *App) !void {
    var dir = Io.Dir.cwd().openDir(app.io, paths.cache_dir, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return app.db.refuse(error.InvalidState, "cannot open {s}: {t}", .{ paths.cache_dir, err }),
    };
    defer dir.close(app.io);
    var names: std.ArrayList([]const u8) = .empty;
    var entries = dir.iterate();
    while (try entries.next(app.io)) |entry| try names.append(app.arena, try app.arena.dupe(u8, entry.name));
    for (names.items) |name| try dir.deleteTree(app.io, name);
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
