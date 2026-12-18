const std = @import("std");
const Io = std.Io;
const args_mod = @import("args.zig");
const branches = @import("branches.zig");
const cli = @import("cli.zig");
const config_mod = @import("config.zig");
const date = @import("date.zig");
const db_mod = @import("db.zig");
const files = @import("files.zig");
const git = @import("git.zig");
const lock_mod = @import("lock.zig");
const migrate = @import("migrate.zig");
const paths = @import("paths.zig");
const Session = @import("sessions.zig").Session;

const Allocator = std.mem.Allocator;
const Db = db_mod.Db;

/// Held while data is written, also while git runs for the change.
pub const lock_path = paths.localhub_dir ++ "/tmp/lh.lock";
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
    /// The Claude Code session that runs the command.
    session: ?Session = null,
    lock: ?lock_mod.Lock = null,
    /// The environment lh was started with, which commands run with.
    environ: ?*const std.process.Environ.Map = null,
    /// Where the project's pages are in `lh serve`: "/projects/x". Links in its text go there.
    base: []const u8 = "",

    /// `by` is who uses it, and when.
    pub fn open(gpa: Allocator, arena: Allocator, io: Io, by: db_mod.By) !App {
        const config = try config_mod.read(arena, io, config_mod.path);
        return .{ .gpa = gpa, .arena = arena, .io = io, .config = config, .db = try .open(gpa, db_mod.db_path), .by = by };
    }

    /// Undoes a transaction that is not committed.
    pub fn close(app: *App) void {
        app.db.close();
        app.releaseLock();
    }

    /// Takes the lock and starts a transaction. Ending without `commit` undoes it.
    pub fn begin(app: *App) !void {
        app.lock = try .acquire(app.io, lock_path);
        try app.db.begin();
    }

    pub fn commit(app: *App) !void {
        try app.db.commit();
        app.releaseLock();
    }

    pub fn releaseLock(app: *App) void {
        if (app.lock) |*lock| lock.release();
        app.lock = null;
    }

    pub fn print(app: *App, comptime format: []const u8, args: anytype) !void {
        try cli.print(app.io, format, args);
    }

    pub fn fail(app: *App, comptime format: []const u8, args: anytype) noreturn {
        cli.fail(app.io, format, args);
    }

    /// Notes that the session works on these items, to tell it about requests for
    /// them. A failure does not matter to the command.
    pub fn noteWork(app: *App, ids: []const u32) void {
        if (ids.len == 0) return;
        if (app.session) |session| session.addItems(ids) catch {};
    }

    /// The branch that new branches start from and proposals merge into.
    pub fn baseBranch(app: *App) ![]const u8 {
        return try app.findBaseBranch() orelse
            app.db.refuse(error.InvalidState, "no base branch: run `lh config set base_branch <branch>`", .{});
    }

    pub fn findBaseBranch(app: *App) !?[]const u8 {
        if (app.config.base_branch.len > 0) return app.config.base_branch;
        for ([_][]const u8{ "main", "master" }) |name| {
            if (try git.branchExists(app.arena, app.io, name)) return name;
        }
        return null;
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

    /// Like `commitsOf`, also for an issue, which has none.
    pub fn commitsOfItem(app: *App, id: u32) !?db_mod.items.Commits {
        const item = try db_mod.items.get(&app.db, app.arena, id);
        return if (item.kind == .proposal) try app.commitsOf(id) else null;
    }

    /// The newest commit of a proposal. Null for an issue or without a branch.
    pub fn headOf(app: *App, id: u32) !?[]const u8 {
        return if (try app.commitsOfItem(id)) |commits| commits.head else null;
    }

    /// Refuses a comment on a line that the commit does not have.
    pub fn checkPlace(app: *App, hash: []const u8, path: []const u8, line: ?u32) !void {
        const text = try branches.readFile(app.arena, app.io, hash, path) orelse
            return app.db.refuse(error.InvalidRequest, "there is no {s} in {s}", .{ path, hash[0..10] });
        const last = branches.countLines(text);
        if (line) |number| if (number == 0 or number > last) {
            return app.db.refuse(error.InvalidRequest, "{s} has {d} lines in {s}", .{ path, last, hash[0..10] });
        };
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

    if (migrate.isNeeded(io)) {
        cli.fail(io, "the issues of this project are still in files: run `lh update` first", .{});
    }
    const at = date.utcNow(io);
    const by: db_mod.By = .{ .author = try findAuthor(arena, io, init.environ_map), .at = &at };
    var app = App.open(init.gpa, arena, io, by) catch |err| switch (err) {
        error.NewerDatabase => cli.fail(io, "a newer lh wrote {s}: update lh", .{db_mod.db_path}),
        else => cli.fail(io, "cannot open {s}: {t}", .{ db_mod.db_path, err }),
    };
    defer app.close();
    app.environ = init.environ_map;
    if (init.environ_map.get("CLAUDE_CODE_SESSION_ID")) |id| app.session = .init(arena, io, id);
    app.noteWork(try itemsIn(arena, args));
    command(&app, args) catch |err| {
        if (app.db.explain(err)) |reason| app.fail("{s}", .{reason});
        return err;
    };
}

/// The items a command is about: the numbers at its start, after a subcommand.
fn itemsIn(arena: Allocator, args: []const [:0]const u8) ![]const u32 {
    var ids: std.ArrayList(u32) = .empty;
    for (args, 0..) |arg, i| {
        const target = args_mod.parseTarget(arg) orelse if (i == 0) continue else break;
        try ids.append(arena, target.item);
    }
    return ids.items;
}

test itemsIn {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const [:0]const u8, []const u32 }{
        .{ &.{ "13", "--json" }, &.{13} },
        .{ &.{ "13.2", "13.4", "--note", "7" }, &.{ 13, 13 } },
        .{ &.{ "approve", "#13" }, &.{13} },
        .{ &.{ "create", "Title", "13" }, &.{} },
        .{ &.{ "list", "--all" }, &.{} },
        .{ &.{}, &.{} },
    };
    for (cases) |case| try std.testing.expectEqualSlices(u32, case[1], try itemsIn(arena.allocator(), case[0]));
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
