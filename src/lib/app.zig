const std = @import("std");
const Io = std.Io;
const branches = @import("branches.zig");
const cli = @import("cli.zig");
const config_mod = @import("config.zig");
const date = @import("date.zig");
const db_mod = @import("db.zig");
const files = @import("files.zig");
const git = @import("git.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const Db = db_mod.Db;

/// Held while data is written, also while git runs for the change.
const lock_path = paths.localhub_dir ++ "/tmp/lh.lock";
const old_issues_dir = paths.localhub_dir ++ "/issues";
const human_fallback = "user";

/// What a command on issues and proposals works with.
pub const App = struct {
    gpa: Allocator,
    /// Freed when the command ends.
    arena: Allocator,
    io: Io,
    config: config_mod.Config,
    db: Db,
    by: db_mod.By,
    lock: ?lock_mod.Lock = null,

    /// Takes the lock and starts a transaction. Ending without `commit` undoes it.
    pub fn begin(app: *App) !void {
        app.lock = try .acquire(app.io, lock_path);
        try app.db.begin();
    }

    pub fn commit(app: *App) !void {
        try app.db.commit();
        app.releaseLock();
    }

    fn releaseLock(app: *App) void {
        if (app.lock) |*lock| lock.release();
        app.lock = null;
    }

    pub fn print(app: *App, comptime format: []const u8, args: anytype) !void {
        try cli.print(app.io, format, args);
    }

    pub fn fail(app: *App, comptime format: []const u8, args: anytype) noreturn {
        cli.fail(app.io, format, args);
    }

    /// The branch that new branches start from and proposals merge into.
    pub fn baseBranch(app: *App) ![]const u8 {
        if (app.config.base_branch.len > 0) return app.config.base_branch;
        for ([_][]const u8{ "main", "master" }) |name| {
            if (try git.branchExists(app.arena, app.io, name)) return name;
        }
        app.fail("no base branch: run `lh config set base_branch <branch>`", .{});
    }

    /// The first and last commit of a proposal, or null if it has no branch. Keeps
    /// the last one from being deleted by git.
    pub fn commitsOf(app: *App, id: u32) !?db_mod.items.Commits {
        const proposal = try db_mod.proposals.get(&app.db, app.arena, id);
        if (proposal.base_commit) |base| {
            if (proposal.head_commit) |head| return .{ .base = base, .head = head };
        }
        const branch = proposal.branch orelse return null;
        const head = try branches.tip(app.arena, app.io, branch) orelse return null;
        const base = try branches.mergeBase(app.arena, app.io, proposal.base_branch, head) orelse return null;
        try branches.keepCommit(app.arena, app.io, id, head);
        return .{ .base = base, .head = head };
    }

    /// Warns when the branch has changes that a proposal does not show.
    pub fn warnUncommitted(app: *App, branch: []const u8) !void {
        if (try branches.dirtyWorktree(app.arena, app.io, branch)) |worktree| {
            cli.warn(app.io, "uncommitted changes in {s} are not part of the proposal", .{worktree});
        }
    }
};

/// Opens the data, runs a command and reports why it failed.
pub fn run(
    init: std.process.Init,
    args: []const [:0]const u8,
    command: *const fn (*App, []const [:0]const u8) anyerror!void,
) !void {
    const io = init.io;
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (!files.exists(io, db_mod.db_path) and files.exists(io, old_issues_dir)) {
        cli.fail(io, "the issues of this project are still in files: run `lh update` first", .{});
    }
    const at = date.utcNow(io);
    const by: db_mod.By = .{ .author = try findAuthor(arena, io, init.environ_map), .at = &at };
    const db = Db.open(init.gpa, db_mod.db_path) catch |err| switch (err) {
        error.NewerDatabase => cli.fail(io, "a newer lh wrote {s}: update lh", .{db_mod.db_path}),
        error.UnexpectedValue => return err,
        else => |cause| cli.fail(io, "cannot open {s}: {t}", .{ db_mod.db_path, cause }),
    };
    var app: App = .{
        .gpa = init.gpa,
        .arena = arena,
        .io = io,
        .config = try config_mod.read(arena, io, config_mod.path),
        .db = db,
        .by = by,
    };
    defer {
        app.releaseLock();
        app.db.close();
    }
    command(&app, args) catch |err| {
        if (app.db.explain(err)) |reason| app.fail("{s}", .{reason});
        return err;
    };
}

/// The AI tool that runs lh, or else the user.
fn findAuthor(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) !db_mod.Author {
    if (environ.get("LH_AGENT")) |name| {
        if (name.len > 0) return .{ .kind = .agent, .name = name };
    }
    if (environ.get("CLAUDECODE") != null) return .{ .kind = .agent, .name = "claude-code" };
    return .{ .kind = .human, .name = try findUserName(arena, io, environ.get("HOME")) };
}

/// `user_name` in ~/.config/lh/config, or else the name git uses.
pub fn findUserName(arena: Allocator, io: Io, home: ?[]const u8) ![]const u8 {
    if (home) |dir| {
        const path = try std.fs.path.join(arena, &.{ dir, ".config/lh/config" });
        if (try files.readOptional(io, arena, path, 1 << 16)) |content| {
            var lines = std.mem.splitScalar(u8, content, '\n');
            while (lines.next()) |line| {
                const equals = std.mem.findScalar(u8, line, '=') orelse continue;
                const value = std.mem.trim(u8, line[equals + 1 ..], " \t\r");
                if (std.mem.eql(u8, std.mem.trim(u8, line[0..equals], " \t"), "user_name") and value.len > 0) return value;
            }
        }
    }
    const result = try git.run(arena, io, &.{ "config", "--get", "user.name" });
    const name = std.mem.trim(u8, result.stdout, " \r\n");
    return if (name.len > 0) name else human_fallback;
}
