//! Jobs and runs. A job starts one command, or the commands of a trigger in order,
//! and one process runs it; each command it starts is a run.

const std = @import("std");
const commands = @import("commands.zig");
const db_mod = @import("../db.zig");
const triggers = @import("triggers.zig");

const Allocator = std.mem.Allocator;
const Event = triggers.Event;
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
    trigger,
};

pub const JobState = enum {
    /// Not started: a job on `merged` waits for the one of its trigger before it.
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
    /// Read from a run whose job has not started, as it waits for a slot; never stored.
    waiting,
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
    /// The trigger of a job of one; null once it is deleted.
    trigger_id: ?u32,
    /// The name of the trigger when it started, and the event it ran on.
    trigger_name: ?[]const u8,
    event: ?Event,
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
    trigger: ?triggers.Trigger = null,
    event: ?Event = null,
    /// What a job of a trigger runs, in order.
    command_ids: []const u32 = &.{},
    proposal_id: ?u32 = null,
    branch: ?[]const u8 = null,
    commit: ?[]const u8 = null,
    worktree: []const u8,
    state: JobState = .waiting,
};

const job_columns = "id, origin, command_id, trigger_id, trigger_name, event, proposal_id, branch, commit_hash, worktree, state, note, pid, author_kind, author, created_at, finished_at";
const run_columns = "id, job_id, position, command_id, name, line, state, exit_code, pid, started_at, finished_at";

pub fn create(db: *Db, new: New, by: By) !u32 {
    const trigger = new.trigger;
    try db.run(
        \\INSERT INTO jobs (origin, command_id, trigger_id, trigger_name, event, proposal_id, branch, commit_hash, worktree, state, author_kind, author, created_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    , .{
        new.origin,      new.command_id, if (trigger) |t| t.id else null, if (trigger) |t| t.name else null, new.event,
        new.proposal_id, new.branch,     new.commit,                      new.worktree,                      new.state,
        by.author.kind,  by.author.name, by.at,
    });
    const id = try db.lastId();
    for (new.command_ids, 0..) |command_id, position| {
        try db.run("INSERT INTO job_commands (job_id, position, command_id) VALUES (?, ?, ?)", .{ id, position, command_id });
    }
    return id;
}

/// What a job of a trigger runs, in order; the commands deleted since are left out.
pub fn listCommands(db: *Db, arena: Allocator, id: u32) ![]commands.Command {
    return db.all(arena, commands.Command, "SELECT " ++ commands.columns ++ " " ++
        "FROM job_commands j JOIN commands c ON c.id = j.command_id WHERE j.job_id = ? ORDER BY j.position", .{id});
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Job {
    const found = try db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no job {d}", .{id});
}

/// Gives a waiting job that no process has to the process `pid`, which runs it
/// once it gets a slot. False if it is not waiting or another process has it.
pub fn claim(db: *Db, arena: Allocator, id: u32, pid: i32) !bool {
    const job = try get(db, arena, id);
    if (job.state != .waiting or job.pid != null) return false;
    try db.run("UPDATE jobs SET pid = ? WHERE id = ?", .{ pid, id });
    return true;
}

/// Marks a job that `pid` claimed as running. False if it is no longer waiting,
/// as when it was cancelled meanwhile.
pub fn start(db: *Db, arena: Allocator, id: u32, pid: i32) !bool {
    const job = try get(db, arena, id);
    if (job.state != .waiting or job.pid != pid) return false;
    try db.run("UPDATE jobs SET state = 'running' WHERE id = ?", .{id});
    return true;
}

/// Whether a job is still waiting, without a transaction.
pub fn isWaiting(db: *Db, arena: Allocator, id: u32) !bool {
    return (try get(db, arena, id)).state == .waiting;
}

/// Ends a waiting or running job, unless it was cancelled meanwhile.
pub fn finish(db: *Db, id: u32, state: JobState, note: ?[]const u8, at: []const u8) !void {
    try db.run("UPDATE jobs SET state = ?, note = coalesce(?, note), finished_at = ? WHERE id = ? AND state IN ('waiting', 'running')", .{ state, note, at, id });
    try endLeftRuns(db);
}

const left_runs = "state = 'running' AND job_id IN (SELECT id FROM jobs WHERE state NOT IN ('waiting', 'running'))";

/// Whether a run is marked as running although its job ended.
pub fn hasLeftRuns(db: *Db, arena: Allocator) !bool {
    const Row = struct { one: u32 };
    return try db.first(arena, Row, "SELECT 1 FROM runs WHERE " ++ left_runs ++ " LIMIT 1", .{}) != null;
}

/// Ends those runs as their jobs ended.
pub fn endLeftRuns(db: *Db) !void {
    try db.run("UPDATE runs SET state = (SELECT j.state FROM jobs j WHERE j.id = runs.job_id), " ++
        "finished_at = (SELECT j.finished_at FROM jobs j WHERE j.id = runs.job_id) WHERE " ++ left_runs, .{});
}

/// The runs of a job, in order.
pub fn listRuns(db: *Db, arena: Allocator, job_id: u32) ![]Run {
    return db.all(arena, Run, "SELECT " ++ entry_run_columns ++ " FROM runs r JOIN jobs j ON j.id = r.job_id WHERE r.job_id = ? ORDER BY r.position", .{job_id});
}

pub fn getRun(db: *Db, arena: Allocator, id: u32) !Run {
    const found = try db.first(arena, Run, "SELECT " ++ run_columns ++ " FROM runs WHERE id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no run {d}", .{id});
}

/// The run at `position` of a job, made now if there is none. One made while the
/// job waited gets the command as it is now, and starts at `at`.
pub fn addRun(db: *Db, arena: Allocator, job_id: u32, position: u32, command: commands.Command, at: []const u8) !u32 {
    const Row = struct { id: u32 };
    if (try db.first(arena, Row, "SELECT id FROM runs WHERE job_id = ? AND position = ?", .{ job_id, position })) |row| {
        try db.run("UPDATE runs SET name = ?, line = ?, started_at = ? WHERE id = ?", .{ command.name, command.line, at, row.id });
        return row.id;
    }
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

/// The newest job of a trigger on an event for a proposal.
pub fn latestOf(db: *Db, arena: Allocator, trigger_id: u32, event: Event, proposal_id: u32) !?Job {
    return db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE trigger_id = ? AND event = ? AND proposal_id = ? ORDER BY id DESC LIMIT 1", .{ trigger_id, event, proposal_id });
}

/// The newest job of each trigger and event for a proposal, also of triggers
/// deleted since.
pub fn listLatestOf(db: *Db, arena: Allocator, proposal_id: u32) ![]Job {
    return db.all(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE id IN (SELECT max(id) FROM jobs WHERE proposal_id = ?1 AND origin = 'trigger' " ++
        "GROUP BY coalesce(CAST(trigger_id AS TEXT), 'name:' || trigger_name), event) ORDER BY id", .{proposal_id});
}

/// The newest job of a trigger on `merged` into the base branch.
pub fn latestOnBase(db: *Db, arena: Allocator, trigger_id: u32, base_branch: []const u8) !?Job {
    return db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs j WHERE trigger_id = ?1 AND event = 'merged' " ++
        "AND EXISTS (SELECT 1 FROM proposals p WHERE p.item_id = j.proposal_id AND p.base_branch = ?2) ORDER BY id DESC LIMIT 1", .{ trigger_id, base_branch });
}

/// Waiting and running jobs of a trigger on an event, for a proposal if not null.
pub fn listActiveOf(db: *Db, arena: Allocator, trigger_id: u32, event: Event, proposal_id: ?u32) ![]Job {
    return db.all(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE trigger_id = ?1 AND event = ?2 AND (?3 IS NULL OR proposal_id = ?3) " ++
        "AND state IN ('waiting', 'running') ORDER BY id", .{ trigger_id, event, proposal_id });
}

/// The oldest job of a trigger that waits, to run after the one that ends.
pub fn nextWaiting(db: *Db, arena: Allocator, trigger_id: u32) !?Job {
    return db.first(arena, Job, "SELECT " ++ job_columns ++ " FROM jobs WHERE trigger_id = ? AND state = 'waiting' ORDER BY id LIMIT 1", .{trigger_id});
}

/// A run with what its job tells about where it ran.
pub const RunEntry = struct {
    run: Run,
    origin: Origin,
    trigger_name: ?[]const u8,
    branch: ?[]const u8,
    commit: ?[]const u8,
    proposal_id: ?u32,
    author: Author,
};

/// The runs of a command, or of all if null, newest first.
pub fn listRunsOf(db: *Db, arena: Allocator, command_id: ?u32, limit: u32) ![]RunEntry {
    return db.all(arena, RunEntry, select_entries ++ "WHERE ?1 IS NULL OR r.command_id = ?1 ORDER BY r.id DESC LIMIT ?2", .{ command_id, limit });
}

pub fn getRunEntry(db: *Db, arena: Allocator, id: u32) !RunEntry {
    const found = try db.first(arena, RunEntry, select_entries ++ "WHERE r.id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no run {d}", .{id});
}

/// The columns of a `Run`, `waiting` while its job waits.
const entry_run_columns = "r.id, r.job_id, r.position, r.command_id, r.name, r.line, " ++
    "CASE WHEN j.state = 'waiting' AND r.state = 'running' THEN 'waiting' ELSE r.state END, r.exit_code, r.pid, r.started_at, r.finished_at";
const select_entries = "SELECT " ++ entry_run_columns ++ ", " ++
    "j.origin, j.trigger_name, j.branch, j.commit_hash, j.proposal_id, j.author_kind, j.author FROM runs r JOIN jobs j ON j.id = r.job_id ";
