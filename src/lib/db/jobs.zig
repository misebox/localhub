//! Jobs and runs. A job starts one command, or the commands of a trigger in order,
//! and one process runs it; each command it starts is a run.

const std = @import("std");
const commands = @import("commands.zig");
const db_mod = @import("../db.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Origin = enum {
    /// `lh run <name>`, in the worktree it runs in.
    cli,
    /// A button of the overview, on the base branch.
    shortcut,
    /// A button of the branch list.
    branch,
    proposal_check,
    after_merge,

    pub fn isTrigger(origin: Origin) bool {
        return origin == .proposal_check or origin == .after_merge;
    }
};

pub const JobState = enum {
    /// Not started: an After Merge waits for the one before it.
    waiting,
    running,
    succeeded,
    failed,
    cancelled,
    interrupted,

    pub fn isFinished(state: JobState) bool {
        return state != .waiting and state != .running;
    }
};

pub const RunState = enum {
    running,
    succeeded,
    failed,
    cancelled,
    interrupted,
};

pub const Job = struct {
    id: u32,
    origin: Origin,
    /// The command of a job that runs one.
    command_id: ?u32,
    proposal_id: ?u32,
    branch: ?[]const u8,
    /// What a worktree of lh checks out; null when it runs in a worktree as it is.
    commit: ?[]const u8,
    worktree: []const u8,
    state: JobState,
    note: ?[]const u8,
    pid: ?i32,
    author: Author,
    created_at: []const u8,
    finished_at: ?[]const u8,
};

pub const Run = struct {
    id: u32,
    job_id: u32,
    position: u32,
    command_id: ?u32,
    name: []const u8,
    line: []const u8,
    state: RunState,
    exit_code: ?i32,
    pid: ?i32,
    started_at: []const u8,
    finished_at: ?[]const u8,
};

pub const New = struct {
    origin: Origin,
    command_id: ?u32 = null,
    proposal_id: ?u32 = null,
    branch: ?[]const u8 = null,
    commit: ?[]const u8 = null,
    worktree: []const u8,
    state: JobState = .waiting,
};

const job_columns = "id, origin, command_id, proposal_id, branch, commit_hash, worktree, state, note, pid, author_kind, author, created_at, finished_at";
const run_columns = "id, job_id, position, command_id, name, line, state, exit_code, pid, started_at, finished_at";

pub fn create(db: *Db, new: New, by: By) !u32 {
    try db.run(
        \\INSERT INTO jobs (origin, command_id, proposal_id, branch, commit_hash, worktree, state, author_kind, author, created_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    , .{ new.origin, new.command_id, new.proposal_id, new.branch, new.commit, new.worktree, new.state, by.author.kind, by.author.name, by.at });
    return db.lastId();
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Job {
    const found = try db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no job {d}", .{id});
}

/// Marks a job as run by the process `pid`. False if it is not waiting.
pub fn start(db: *Db, arena: Allocator, id: u32, pid: i32) !bool {
    const job = try get(db, arena, id);
    if (job.state != .waiting) return false;
    try db.run("UPDATE jobs SET state = 'running', pid = ? WHERE id = ?", .{ pid, id });
    return true;
}

/// Ends a running job, unless it was cancelled meanwhile.
pub fn finish(db: *Db, id: u32, state: JobState, note: ?[]const u8, at: []const u8) !void {
    try db.run("UPDATE jobs SET state = ?, note = coalesce(?, note), finished_at = ? WHERE id = ? AND state IN ('waiting', 'running')", .{ state, note, at, id });
}

/// The runs of a job, in order.
pub fn listRuns(db: *Db, arena: Allocator, job_id: u32) ![]Run {
    return db.all(arena, Run, "SELECT " ++ run_columns ++ " FROM runs WHERE job_id = ? ORDER BY position", .{job_id});
}

pub fn getRun(db: *Db, arena: Allocator, id: u32) !Run {
    const found = try db.first(arena, Run, "SELECT " ++ run_columns ++ " FROM runs WHERE id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no run {d}", .{id});
}

/// The run at `position` of a job, made now if there is none.
pub fn addRun(db: *Db, arena: Allocator, job_id: u32, position: u32, command: commands.Command, at: []const u8) !u32 {
    const Row = struct { id: u32 };
    if (try db.first(arena, Row, "SELECT id FROM runs WHERE job_id = ? AND position = ?", .{ job_id, position })) |row| return row.id;
    try db.run(
        "INSERT INTO runs (job_id, position, command_id, name, line, state, started_at) VALUES (?, ?, ?, ?, ?, 'running', ?)",
        .{ job_id, position, command.id, command.name, command.line, at },
    );
    return db.lastId();
}

pub fn setRunPid(db: *Db, id: u32, pid: i32) !void {
    try db.run("UPDATE runs SET pid = ? WHERE id = ?", .{ pid, id });
}

/// Ends a run that is still running. Returns the state it has then.
pub fn finishRun(db: *Db, arena: Allocator, id: u32, state: RunState, exit_code: ?i32, at: []const u8) !RunState {
    try db.run("UPDATE runs SET state = ?, exit_code = ?, finished_at = ? WHERE id = ? AND state = 'running'", .{ state, exit_code, at, id });
    return (try getRun(db, arena, id)).state;
}

/// Cancels a job that is waiting or running. Returns the processes of its runs
/// that were running, to stop them.
pub fn cancel(db: *Db, arena: Allocator, id: u32, at: []const u8) ![]i32 {
    const job = try get(db, arena, id);
    if (job.state.isFinished()) return db.refuse(error.InvalidState, "it is {t} already", .{job.state});
    return stop(db, arena, id, .cancelled, at);
}

/// Ends a job and its running runs as `state`; returns the processes of those runs.
fn stop(db: *Db, arena: Allocator, id: u32, state: RunState, at: []const u8) ![]i32 {
    const Row = struct { pid: ?i32 };
    const rows = try db.all(arena, Row, "SELECT pid FROM runs WHERE job_id = ? AND state = 'running'", .{id});
    try db.run("UPDATE runs SET state = ?, finished_at = ? WHERE job_id = ? AND state = 'running'", .{ state, at, id });
    try db.run("UPDATE jobs SET state = ?, finished_at = ? WHERE id = ? AND state IN ('waiting', 'running')", .{ state, at, id });
    var pids: std.ArrayList(i32) = .empty;
    for (rows) |row| if (row.pid) |pid| try pids.append(arena, pid);
    return pids.items;
}

/// Jobs that are waiting or running.
pub fn listActive(db: *Db, arena: Allocator) ![]Job {
    return db.all(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE state IN ('waiting', 'running') ORDER BY id", .{});
}

/// Marks a job whose process is gone as interrupted.
pub fn interrupt(db: *Db, arena: Allocator, id: u32, at: []const u8) !void {
    _ = try stop(db, arena, id, .interrupted, at);
}

/// The worktrees of lh that waiting and running jobs have.
pub fn listBusyWorktrees(db: *Db, arena: Allocator) ![]const []const u8 {
    const Row = struct { worktree: []const u8 };
    const rows = try db.all(arena, Row, "SELECT worktree FROM jobs WHERE state IN ('waiting', 'running') AND commit_hash IS NOT NULL", .{});
    const worktrees = try arena.alloc([]const u8, rows.len);
    for (rows, worktrees) |row, *worktree| worktree.* = row.worktree;
    return worktrees;
}

/// The newest job of a trigger for a proposal.
pub fn latestOf(db: *Db, arena: Allocator, proposal_id: u32, origin: Origin) !?Job {
    return db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE proposal_id = ? AND origin = ? ORDER BY id DESC LIMIT 1", .{ proposal_id, origin });
}

/// The newest job of a trigger for any proposal.
pub fn latest(db: *Db, arena: Allocator, origin: Origin) !?Job {
    return db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE origin = ? ORDER BY id DESC LIMIT 1", .{origin});
}

/// Waiting and running jobs of a trigger for a proposal, or for any if null.
pub fn listActiveOf(db: *Db, arena: Allocator, origin: Origin, proposal_id: ?u32) ![]Job {
    return db.all(arena, Job, "SELECT " ++ job_columns ++
        " FROM jobs WHERE origin = ? AND (?2 IS NULL OR proposal_id = ?2) AND state IN ('waiting', 'running') ORDER BY id", .{ origin, proposal_id });
}

/// The oldest After Merge that waits, to run after the one that ends.
pub fn nextWaiting(db: *Db, arena: Allocator, origin: Origin) !?Job {
    return db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE origin = ? AND state = 'waiting' ORDER BY id LIMIT 1", .{origin});
}

/// A run with what its job tells about where it ran.
pub const RunEntry = struct {
    run: Run,
    origin: Origin,
    branch: ?[]const u8,
    commit: ?[]const u8,
    proposal_id: ?u32,
    author: Author,
};

/// The runs of a command, or of all if null, newest first.
pub fn listRunsOf(db: *Db, arena: Allocator, command_id: ?u32, limit: u32) ![]RunEntry {
    return db.all(arena, RunEntry, "SELECT r.id, r.job_id, r.position, r.command_id, r.name, r.line, r.state, r.exit_code, r.pid, r.started_at, r.finished_at, " ++
        "j.origin, j.branch, j.commit_hash, j.proposal_id, j.author_kind, j.author FROM runs r JOIN jobs j ON j.id = r.job_id " ++
        "WHERE ?1 IS NULL OR r.command_id = ?1 ORDER BY r.id DESC LIMIT ?2", .{ command_id, limit });
}

pub fn getRunEntry(db: *Db, arena: Allocator, id: u32) !RunEntry {
    const found = try db.first(arena, RunEntry, "SELECT r.id, r.job_id, r.position, r.command_id, r.name, r.line, r.state, r.exit_code, r.pid, r.started_at, r.finished_at, " ++
        "j.origin, j.branch, j.commit_hash, j.proposal_id, j.author_kind, j.author FROM runs r JOIN jobs j ON j.id = r.job_id WHERE r.id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no run {d}", .{id});
}

/// Refuses to merge unless Proposal Check succeeded at `head`, when it is required
/// and has commands.
pub fn checkPassed(db: *Db, arena: Allocator, proposal_id: u32, head: []const u8) !void {
    if (!try commands.isCheckRequired(db, arena)) return;
    if ((try commands.listTrigger(db, arena, .proposal_check)).len == 0) return;
    const why: []const u8 = if (try latestOf(db, arena, proposal_id, .proposal_check)) |job| blk: {
        const is_at_head = if (job.commit) |commit| std.mem.eql(u8, commit, head) else false;
        if (!is_at_head) break :blk "not run at the newest commit";
        if (job.state == .succeeded) return;
        break :blk @tagName(job.state);
    } else "not run";
    return db.refuse(error.CheckNotPassed, "#{d}: Proposal Check is required and is {s}", .{ proposal_id, why });
}
