//! Running commands: starting jobs in a process of their own, the worktrees they run
//! in, their environment, and their logs.

const std = @import("std");
const Io = std.Io;
const App = @import("app.zig").App;
const branches = @import("branches.zig");
const date = @import("date.zig");
const db_mod = @import("db.zig");
const files = @import("files.zig");
const git = @import("git.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const commands = db_mod.commands;
const jobs = db_mod.jobs;
const proposals = db_mod.proposals;
const Command = commands.Command;

pub const logs_dir = paths.localhub_dir ++ "/logs";
/// Logs kept for each command.
const kept_logs = 20;
/// Lines kept of a log when its run ends.
const kept_lines = 1000;
/// The most of a log that is read to find its last lines.
const max_tail = 4 << 20;
/// Worktrees of lh for runs: `.localhub/worktrees/run-1`, ...
const worktree_prefix = "run-";

// ---- Registering ----

/// Adds a command, or changes `old` by the fields that are set. Returns its id.
pub fn save(app: *App, old: ?Command, fields: commands.Fields) !u32 {
    try checkLinks(app, fields.dir orelse "", fields.env_files orelse &.{});
    try app.begin();
    const id = if (old) |command| blk: {
        _ = try commands.edit(&app.db, app.arena, command.id, fields, app.by);
        break :blk command.id;
    } else try commands.create(&app.db, app.arena, fields, app.by);
    try app.commit();
    if (old) |command| if (fields.name) |name| try renameLogs(app, command.name, name);
    return id;
}

/// Deletes a command with its runs and logs.
pub fn remove(app: *App, command: Command) !void {
    try app.begin();
    try refreshStale(app);
    try commands.delete(&app.db, app.arena, command.id);
    try app.commit();
    try deleteLogs(app, command.name);
}

// ---- Starting ----

/// Starts a command on `branch`. From the branch's page or list, it runs in the
/// worktree where the branch is checked out, as it is; otherwise in a worktree of
/// lh, on the branch's newest commit. Returns the run.
pub fn startCommand(app: *App, command: Command, origin: jobs.Origin, branch: []const u8) !u32 {
    try app.begin();
    try refreshStale(app);
    const commit = try branches.tip(app.arena, app.io, branch) orelse
        return app.db.refuse(error.NotFound, "there is no branch {s}", .{branch});
    const checkout = if (origin == .branch) try git.worktreeOf(app.arena, app.io, branch) else null;
    const job_id = try jobs.create(&app.db, .{
        .origin = origin,
        .command_id = command.id,
        .branch = branch,
        .commit = if (checkout == null) commit else null,
        .worktree = checkout orelse try freeWorktree(app),
    }, app.by);
    const run_id = try jobs.addRun(&app.db, app.arena, job_id, 0, command, app.by.at);
    try app.commit();
    try launch(app, job_id);
    return run_id;
}

/// Starts Proposal Check on the newest commit of a proposal and cancels the one
/// that runs. Null if it has no commands or the proposal no branch; with `must`,
/// that is refused.
pub fn startCheck(app: *App, proposal_id: u32, must: bool) !?u32 {
    try app.begin();
    try refreshStale(app);
    const item = try db_mod.items.getLiveOf(&app.db, app.arena, proposal_id, .proposal);
    const proposal = try proposals.get(&app.db, app.arena, proposal_id);
    const list = try commands.listTrigger(&app.db, app.arena, .proposal_check);
    const branch = proposal.branch orelse "";
    const commit = if (item.state.isFinished() or list.len == 0 or branch.len == 0) null else try branches.tip(app.arena, app.io, branch);
    const head = commit orelse {
        app.db.rollback();
        app.releaseLock();
        if (!must) return null;
        if (item.state.isFinished()) return app.db.refuse(error.InvalidState, "#{d} is {t}", .{ proposal_id, item.state });
        if (list.len == 0) return app.db.refuse(error.InvalidState, "Proposal Check has no commands: run `lh trigger check <name>...`", .{});
        return app.db.refuse(error.InvalidState, "#{d} has no branch", .{proposal_id});
    };
    var stopped: std.ArrayList(i32) = .empty;
    for (try jobs.listActiveOf(&app.db, app.arena, .proposal_check, proposal_id)) |old| {
        try stopped.appendSlice(app.arena, try jobs.cancel(&app.db, app.arena, old.id, app.by.at));
    }
    const job_id = try jobs.create(&app.db, .{
        .origin = .proposal_check,
        .proposal_id = proposal_id,
        .branch = branch,
        .commit = head,
        .worktree = try freeWorktree(app),
    }, app.by);
    try app.commit();
    for (stopped.items) |pid| stop(pid);
    try launch(app, job_id);
    return job_id;
}

/// Starts Proposal Check of each draft or open proposal whose newest commit it has
/// not run on. What `lh serve` does every few seconds.
pub fn checkNewCommits(app: *App) !void {
    if ((try commands.listTrigger(&app.db, app.arena, .proposal_check)).len == 0) return;
    for (try proposals.list(&app.db, app.arena)) |proposal| {
        if (proposal.state.isFinished()) continue;
        const head = try branches.tip(app.arena, app.io, proposal.branch orelse continue) orelse continue;
        if (try jobs.latestOf(&app.db, app.arena, proposal.id, .proposal_check)) |job| {
            if (std.mem.eql(u8, job.commit orelse "", head)) continue;
        }
        _ = try startCheck(app, proposal.id, false);
    }
}

/// Starts After Merge on a merge commit, or lets it wait for the one that runs; a
/// job that waited for it already gives way. Null if it has no commands.
pub fn startAfterMerge(app: *App, proposal_id: u32, commit: []const u8, base_branch: []const u8) !?u32 {
    try app.begin();
    try refreshStale(app);
    if ((try commands.listTrigger(&app.db, app.arena, .after_merge)).len == 0) {
        app.db.rollback();
        app.releaseLock();
        return null;
    }
    var is_busy = false;
    for (try jobs.listActiveOf(&app.db, app.arena, .after_merge, null)) |other| switch (other.state) {
        .waiting => _ = try jobs.cancel(&app.db, app.arena, other.id, app.by.at),
        else => is_busy = true,
    };
    const job_id = try jobs.create(&app.db, .{
        .origin = .after_merge,
        .proposal_id = proposal_id,
        .branch = base_branch,
        .commit = commit,
        .worktree = try freeWorktree(app),
    }, app.by);
    try app.commit();
    if (!is_busy) try launch(app, job_id);
    return job_id;
}

/// Runs a command in the worktree that lh was started in, as it is, writing its
/// output to the terminal too. Returns the exit code.
pub fn runHere(app: *App, command: Command) !u8 {
    const top = try git.run(app.arena, app.io, &.{ "rev-parse", "--show-toplevel" });
    if (!top.success()) return app.db.refuse(error.InvalidState, "not in a git worktree", .{});
    try app.begin();
    const job_id = try jobs.create(&app.db, .{
        .origin = .cli,
        .command_id = command.id,
        .branch = try git.currentBranch(app.arena, app.io),
        .worktree = std.mem.trim(u8, top.stdout, " \r\n"),
    }, app.by);
    _ = try jobs.start(&app.db, app.arena, job_id, processId());
    _ = try jobs.addRun(&app.db, app.arena, job_id, 0, command, app.by.at);
    try app.commit();
    const state = try execute(app, job_id, .terminal);
    const run = (try jobs.listRuns(&app.db, app.arena, job_id))[0];
    return switch (state) {
        .succeeded => 0,
        else => if (run.exit_code) |code| @intCast(@max(1, @min(code, 255))) else 1,
    };
}

/// What `lh run-job` does: runs a job that waits, then the After Merge that waits
/// for it.
pub fn runJob(app: *App, first_id: u32) !void {
    var next: ?u32 = first_id;
    while (next) |job_id| {
        try app.begin();
        const is_mine = try jobs.start(&app.db, app.arena, job_id, processId());
        try app.commit();
        if (!is_mine) return;
        const job = try jobs.get(&app.db, app.arena, job_id);
        _ = try execute(app, job_id, .background);
        if (job.origin != .after_merge) return;
        next = if (try jobs.nextWaiting(&app.db, app.arena, .after_merge)) |waiting| waiting.id else null;
    }
}

/// Starts `lh run-job <id>` in a process of its own that outlives this one.
fn launch(app: *App, job_id: u32) !void {
    const lh = try std.process.executablePathAlloc(app.io, app.arena);
    const id = try std.fmt.allocPrint(app.arena, "{d}", .{job_id});
    var child = try std.process.spawn(app.io, .{
        .argv = &.{ "sh", "-c", "\"$0\" run-job \"$1\" </dev/null >/dev/null 2>&1 &", lh, id },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        // Away from the terminal, so Ctrl-C there does not stop it.
        .pgid = 0,
    });
    _ = try child.wait(app.io);
}

/// A worktree of lh that no waiting or running job has.
fn freeWorktree(app: *App) ![]const u8 {
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    const busy = try jobs.listBusyWorktrees(&app.db, app.arena);
    var number: u32 = 1;
    while (true) : (number += 1) {
        const name = try std.fmt.allocPrint(app.arena, "{s}{d}", .{ worktree_prefix, number });
        const path = try std.fs.path.join(app.arena, &.{ root, paths.worktrees_dir, name });
        for (busy) |other| {
            if (std.mem.eql(u8, other, path)) break;
        } else return path;
    }
}

// ---- Cancelling ----

/// Cancels the job of a run, and stops what it runs.
pub fn cancelRun(app: *App, run_id: u32) !void {
    try app.begin();
    try refreshStale(app);
    const run = try jobs.getRun(&app.db, app.arena, run_id);
    const pids = try jobs.cancel(&app.db, app.arena, run.job_id, app.by.at);
    try app.commit();
    for (pids) |pid| stop(pid);
}

/// Stops the process group of a command, or the process alone if it leads none.
fn stop(pid: i32) void {
    if (pid <= 0) return;
    std.posix.kill(-pid, .TERM) catch std.posix.kill(pid, .TERM) catch {};
}

/// Marks jobs whose process is gone as interrupted, and starts an After Merge that
/// waits for nothing. Outside a transaction, it takes one when there is such a job.
pub fn refreshStale(app: *App) !void {
    if (app.lock != null) return markStale(app);
    for (try jobs.listActive(&app.db, app.arena)) |job| {
        const is_stale = switch (job.state) {
            .running => if (job.pid) |pid| !isAlive(pid) else false,
            else => job.origin == .after_merge or neverStarted(app, job),
        };
        if (is_stale) break;
    } else return;
    try app.begin();
    try markStale(app);
    try app.commit();
}

fn markStale(app: *App) !void {
    var is_after_merge_running = false;
    var waiting_after_merge: ?u32 = null;
    for (try jobs.listActive(&app.db, app.arena)) |job| {
        if (job.state == .running) {
            const pid = job.pid orelse continue;
            if (!isAlive(pid)) {
                try jobs.interrupt(&app.db, app.arena, job.id, app.by.at);
            } else if (job.origin == .after_merge) is_after_merge_running = true;
        } else if (job.origin == .after_merge) {
            if (waiting_after_merge == null) waiting_after_merge = job.id;
        } else if (neverStarted(app, job)) {
            try jobs.finish(&app.db, job.id, .interrupted, "it did not start", app.by.at);
        }
    }
    if (!is_after_merge_running) if (waiting_after_merge) |id| try launch(app, id);
}

/// How long a job may wait for its process to take it. Only an After Merge waits
/// for another job; the others wait only for `lh run-job` to start.
const start_timeout_seconds = 60;

fn neverStarted(app: *App, job: jobs.Job) bool {
    return isPastStart(job, app.by.at);
}

fn isPastStart(job: jobs.Job, now_text: []const u8) bool {
    if (job.state != .waiting or job.origin == .after_merge) return false;
    const created = date.parseUtc(job.created_at) orelse return false;
    const now = date.parseUtc(now_text) orelse return false;
    return now - created > start_timeout_seconds;
}

test isPastStart {
    const job: jobs.Job = .{
        .id = 1,
        .origin = .shortcut,
        .command_id = 1,
        .proposal_id = null,
        .branch = "main",
        .commit = null,
        .worktree = "w",
        .state = .waiting,
        .note = null,
        .pid = null,
        .author = .{ .kind = .human, .name = "user" },
        .created_at = "2026-12-18T08:00:00Z",
        .finished_at = null,
    };
    try std.testing.expect(!isPastStart(job, "2026-12-18T08:01:00Z"));
    try std.testing.expect(isPastStart(job, "2026-12-18T08:01:01Z"));
    var after_merge = job;
    after_merge.origin = .after_merge;
    try std.testing.expect(!isPastStart(after_merge, "2026-12-18T09:00:00Z"));
    var running = job;
    running.state = .running;
    try std.testing.expect(!isPastStart(running, "2026-12-18T09:00:00Z"));
}

fn isAlive(pid: i32) bool {
    std.posix.kill(pid, @fromBackingInt(@intCast(0))) catch |err| return err == error.PermissionDenied;
    return true;
}

fn processId() i32 {
    return @intCast(std.posix.system.getpid());
}

// ---- Running ----

const Output = enum { background, terminal };

/// Runs the commands of a job in order and stops at the first that does not
/// succeed. Returns how the job ended.
fn execute(app: *App, job_id: u32, output: Output) !jobs.JobState {
    const job = try jobs.get(&app.db, app.arena, job_id);
    const list: []const Command = if (job.command_id) |id|
        &.{try commands.getById(&app.db, app.arena, id)}
    else
        try commands.listTrigger(&app.db, app.arena, if (job.origin == .after_merge) .after_merge else .proposal_check);
    if (job.commit) |commit| {
        if (try prepareWorktree(app, job.worktree, commit)) |problem| return finish(app, job_id, .failed, problem);
    }
    for (list, 0..) |command, position| {
        try app.begin();
        if ((try jobs.get(&app.db, app.arena, job_id)).state.isFinished()) {
            try app.commit();
            return .cancelled;
        }
        const run_id = try jobs.addRun(&app.db, app.arena, job_id, @intCast(position), command, app.by.at);
        try app.commit();
        const result = try runCommand(app, job.worktree, command, run_id, output);
        try app.begin();
        const state = try jobs.finishRun(&app.db, app.arena, run_id, result.state, result.exit_code, nowText(app));
        try app.commit();
        if (state != .succeeded) return finish(app, job_id, switch (state) {
            .cancelled => .cancelled,
            .interrupted => .interrupted,
            else => .failed,
        }, null);
    }
    return finish(app, job_id, .succeeded, null);
}

fn finish(app: *App, job_id: u32, state: jobs.JobState, note: ?[]const u8) !jobs.JobState {
    try app.begin();
    try jobs.finish(&app.db, job_id, state, note, nowText(app));
    try app.commit();
    return (try jobs.get(&app.db, app.arena, job_id)).state;
}

/// The time now, for what ends after `app.by.at` was taken.
fn nowText(app: *App) []const u8 {
    const now = date.utcNow(app.io);
    return app.arena.dupe(u8, &now) catch app.by.at;
}

/// Checks out `commit` in a worktree of lh, made if missing. Files that git
/// ignores, such as installed packages, stay. Returns why it failed, or null.
fn prepareWorktree(app: *App, worktree: []const u8, commit: []const u8) !?[]const u8 {
    const arena = app.arena;
    const root = try std.process.currentPathAlloc(app.io, arena);
    const dot_git = try std.fs.path.join(arena, &.{ worktree, ".git" });
    if (files.exists(app.io, dot_git)) {
        const checkout = try git.runIn(arena, app.io, worktree, &.{ "checkout", "--detach", "--force", "--quiet", commit });
        if (!checkout.success()) return try describe(arena, "git checkout", checkout);
        const clean = try git.runIn(arena, app.io, worktree, &.{ "clean", "-fd", "--quiet" });
        if (!clean.success()) return try describe(arena, "git clean", clean);
        return null;
    }
    _ = try git.runIn(arena, app.io, root, &.{ "worktree", "prune" });
    const add = try git.runIn(arena, app.io, root, &.{ "worktree", "add", "--detach", "--quiet", worktree, commit });
    return if (add.success()) null else try describe(arena, "git worktree add", add);
}

fn describe(arena: Allocator, what: []const u8, result: git.GitResult) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s} failed: {s}", .{ what, std.mem.trim(u8, result.stderr, " \r\n") });
}

const Result = struct { state: jobs.RunState, exit_code: ?i32 = null };

/// Runs one command with `sh -c`, its output going to its log.
fn runCommand(app: *App, worktree: []const u8, command: Command, run_id: u32, output: Output) !Result {
    const arena = app.arena;
    const log_path = try logPath(arena, command.name, run_id);
    try Io.Dir.cwd().createDirPath(app.io, std.fs.path.dirname(log_path) orelse logs_dir);
    pruneLogs(app, command.name, run_id);
    const log = try Io.Dir.cwd().createFile(app.io, log_path, .{});
    defer log.close(app.io);
    var sink: Sink = .{ .io = app.io, .log = log, .output = output };

    const cwd = resolveInside(arena, app.io, worktree, command.dir) catch |err| {
        sink.say(arena, "the directory {s} {s}", .{ if (command.dir.len > 0) command.dir else ".", explain(err) });
        return .{ .state = .failed };
    };
    var env = buildEnv(app, command) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            sink.say(arena, "{s}", .{app.db.refusal});
            return .{ .state = .failed };
        },
    };
    defer env.deinit();

    var child = std.process.spawn(app.io, .{
        .argv = &.{ "sh", "-c", try std.mem.concat(arena, u8, &.{ "exec 2>&1\n", command.line }) },
        .cwd = .{ .path = cwd },
        .environ_map = &env,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .ignore,
        // A group of its own, to stop what it starts too; in a terminal, Ctrl-C stops it.
        .pgid = if (output == .background) 0 else null,
    }) catch |err| {
        sink.say(arena, "cannot start sh: {t}", .{err});
        return .{ .state = .failed };
    };
    const pid: i32 = if (child.id) |id| @intCast(id) else 0;
    try app.begin();
    try jobs.setRunPid(&app.db, run_id, pid);
    const is_cancelled = (try jobs.getRun(&app.db, arena, run_id)).state != .running;
    try app.commit();
    if (is_cancelled) stop(pid);

    if (child.stdout) |pipe| {
        var buffer: [16 << 10]u8 = undefined;
        while (true) {
            const count = pipe.readStreaming(app.io, &.{&buffer}) catch break;
            if (count == 0) break;
            sink.write(buffer[0..count]);
        }
    }
    const term = try child.wait(app.io);
    trimLog(app, log_path);
    return switch (term) {
        .exited => |code| .{ .state = if (code == 0) .succeeded else .failed, .exit_code = code },
        .signal => |signal| .{ .state = .failed, .exit_code = 128 + @as(i32, @intCast(@backingInt(signal))) },
        else => .{ .state = .failed },
    };
}

/// Where the output of a run goes.
const Sink = struct {
    io: Io,
    log: Io.File,
    output: Output,
    size: u64 = 0,

    fn write(sink: *Sink, bytes: []const u8) void {
        sink.log.writePositionalAll(sink.io, bytes, sink.size) catch {};
        sink.size += bytes.len;
        if (sink.output == .terminal) Io.File.stdout().writeStreamingAll(sink.io, bytes) catch {};
    }

    /// A line of lh in the log.
    fn say(sink: *Sink, arena: Allocator, comptime format: []const u8, args: anytype) void {
        const text = std.fmt.allocPrint(arena, "lh: " ++ format ++ "\n", args) catch return;
        sink.write(text);
    }
};

fn explain(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "does not exist",
        error.OutsideRoot => "is outside the worktree",
        error.NotDir => "is not a directory",
        else => @errorName(err),
    };
}

/// `relative` inside `root`, with the links followed. Refuses one outside it.
fn resolveInside(arena: Allocator, io: Io, root: []const u8, relative: []const u8) ![]const u8 {
    const real_root = try Io.Dir.realPathFileAbsoluteAlloc(io, root, arena);
    const path = if (relative.len == 0) root else try std.fs.path.join(arena, &.{ root, relative });
    const real = try Io.Dir.realPathFileAbsoluteAlloc(io, path, arena);
    if (std.mem.eql(u8, real, real_root)) return real;
    if (!std.mem.startsWith(u8, real, real_root) or real[real_root.len] != '/') return error.OutsideRoot;
    return real;
}

/// The environment of lh, then the env files, then the variables of the command.
/// A problem is in `app.db.refusal`.
fn buildEnv(app: *App, command: Command) !std.process.Environ.Map {
    var env: std.process.Environ.Map = if (app.environ) |inherited| try inherited.clone(app.gpa) else .init(app.gpa);
    errdefer env.deinit();
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    for (try commands.listEnvFiles(&app.db, app.arena, command.id)) |relative| {
        const path = resolveInside(app.arena, app.io, root, relative) catch |err| {
            return app.db.refuse(error.InvalidState, "the env file {s} {s}", .{ relative, explain(err) });
        };
        const text = Io.Dir.cwd().readFileAlloc(app.io, path, app.arena, .limited(1 << 20)) catch |err| {
            return app.db.refuse(error.InvalidState, "cannot read the env file {s}: {t}", .{ relative, err });
        };
        var pairs = EnvPairs{ .rest = std.mem.splitScalar(u8, text, '\n') };
        while (pairs.next()) |pair| try env.put(pair.name, pair.value);
    }
    for (try commands.listEnv(&app.db, app.arena, command.id)) |variable| try env.put(variable.name, variable.value);
    return env;
}

/// The `NAME=value` lines of an env file. Blank lines, `#` comments and `export `
/// are skipped; a value in matching quotes loses them.
const EnvPairs = struct {
    rest: std.mem.SplitIterator(u8, .scalar),

    fn next(pairs: *EnvPairs) ?commands.EnvVar {
        while (pairs.rest.next()) |raw| {
            var line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0 or line[0] == '#') continue;
            if (std.mem.startsWith(u8, line, "export ")) line = std.mem.trimStart(u8, line["export ".len..], " \t");
            const equals = std.mem.findScalar(u8, line, '=') orelse continue;
            const name = std.mem.trim(u8, line[0..equals], " \t");
            if (!commands.isEnvName(name)) continue;
            var value = std.mem.trim(u8, line[equals + 1 ..], " \t");
            if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0]) value = value[1 .. value.len - 1];
            return .{ .name = name, .value = value };
        }
        return null;
    }
};

// ---- Logs ----

pub fn logPath(arena: Allocator, name: []const u8, run_id: u32) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}/{s}/{d}.log", .{ logs_dir, name, run_id });
}

/// The log of a run; empty if there is none.
pub fn readLog(app: *App, run: jobs.Run) ![]const u8 {
    const id = run.command_id orelse return "";
    const command = try commands.getById(&app.db, app.arena, id);
    const path = try logPath(app.arena, command.name, run.id);
    return try readTail(app.arena, app.io, path) orelse "";
}

/// The last part of a file, up to `max_tail`; null if it is missing.
fn readTail(arena: Allocator, io: Io, path: []const u8) !?[]const u8 {
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(io);
    const size = try file.length(io);
    const start = size -| max_tail;
    const buffer = try arena.alloc(u8, @intCast(size - start));
    const count = try file.readPositionalAll(io, buffer, start);
    return buffer[0..count];
}

/// Keeps the last lines of a log.
fn trimLog(app: *App, path: []const u8) void {
    const text = (readTail(app.arena, app.io, path) catch return) orelse return;
    const tail = lastLines(text, kept_lines);
    if (tail.len < text.len) files.writeAtomic(app.io, path, tail) catch {};
}

fn lastLines(text: []const u8, count: usize) []const u8 {
    var seen: usize = 0;
    var i = text.len;
    if (i > 0 and text[i - 1] == '\n') i -= 1;
    while (i > 0) : (i -= 1) {
        if (text[i - 1] == '\n') {
            seen += 1;
            if (seen == count) return text[i..];
        }
    }
    return text;
}

/// Deletes the logs of a command but the newest ones, `current` among them.
fn pruneLogs(app: *App, name: []const u8, current: u32) void {
    const dir_path = std.fmt.allocPrint(app.arena, "{s}/{s}", .{ logs_dir, name }) catch return;
    var dir = Io.Dir.cwd().openDir(app.io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(app.io);
    var numbers: std.ArrayList(u32) = .empty;
    var entries = dir.iterate();
    while (entries.next(app.io) catch null) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".log")) continue;
        const number = std.fmt.parseInt(u32, entry.name[0 .. entry.name.len - ".log".len], 10) catch continue;
        if (number != current) numbers.append(app.arena, number) catch return;
    }
    std.mem.sort(u32, numbers.items, {}, std.sort.desc(u32));
    if (numbers.items.len < kept_logs) return;
    for (numbers.items[kept_logs - 1 ..]) |number| {
        const file_name = std.fmt.allocPrint(app.arena, "{d}.log", .{number}) catch return;
        dir.deleteFile(app.io, file_name) catch {};
    }
}

/// Moves the logs of a renamed command.
pub fn renameLogs(app: *App, old: []const u8, new: []const u8) !void {
    if (std.mem.eql(u8, old, new)) return;
    const from = try std.fmt.allocPrint(app.arena, "{s}/{s}", .{ logs_dir, old });
    const to = try std.fmt.allocPrint(app.arena, "{s}/{s}", .{ logs_dir, new });
    Io.Dir.cwd().rename(from, Io.Dir.cwd(), to, app.io) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

pub fn deleteLogs(app: *App, name: []const u8) !void {
    const path = try std.fmt.allocPrint(app.arena, "{s}/{s}", .{ logs_dir, name });
    try Io.Dir.cwd().deleteTree(app.io, path);
}

/// Refuses a directory or env file that leads outside its root through a link.
pub fn checkLinks(app: *App, dir: []const u8, env_files: []const []const u8) !void {
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    if (dir.len > 0) if (resolveInside(app.arena, app.io, root, dir)) |_| {} else |err| if (err == error.OutsideRoot) {
        return app.db.refuse(error.InvalidRequest, "the directory {s} is outside the worktree", .{dir});
    };
    for (env_files) |path| if (resolveInside(app.arena, app.io, root, path)) |_| {} else |err| if (err == error.OutsideRoot) {
        return app.db.refuse(error.InvalidRequest, "the env file {s} is outside the repository", .{path});
    };
}

const testing = std.testing;

test lastLines {
    try testing.expectEqualStrings("b\nc\n", lastLines("a\nb\nc\n", 2));
    try testing.expectEqualStrings("b\nc", lastLines("a\nb\nc", 2));
    try testing.expectEqualStrings("a\n", lastLines("a\n", 5));
}

test EnvPairs {
    var pairs = EnvPairs{ .rest = std.mem.splitScalar(u8, "# note\nA=1\n\nexport B = \"two words\"\nC='x'\n9X=no\nbad line\n", '\n') };
    const expected = [_]commands.EnvVar{ .{ .name = "A", .value = "1" }, .{ .name = "B", .value = "two words" }, .{ .name = "C", .value = "x" } };
    for (expected) |want| {
        const got = pairs.next() orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings(want.name, got.name);
        try testing.expectEqualStrings(want.value, got.value);
    }
    try testing.expectEqual(null, pairs.next());
}
