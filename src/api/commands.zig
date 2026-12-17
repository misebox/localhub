//! Commands, their runs, and the triggers that run them.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const db_mod = @import("../lib/db.zig");
const json = @import("../lib/json.zig");
const running = @import("../lib/running.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const commands = db_mod.commands;
const jobs = db_mod.jobs;

/// Runs a command page lists.
const listed_runs = 50;

const CommandView = struct {
    id: u32,
    name: []const u8,
    line: []const u8,
    dir: []const u8,
    env_files: []const []const u8,
    env: []const commands.EnvVar,
    is_shortcut: bool,
    /// The triggers that run it.
    triggers: []const commands.Trigger,
    last_run: ?RunView,
};

pub const RunView = struct {
    id: u32,
    name: []const u8,
    line: []const u8,
    /// The command as it is named now; null once it is deleted.
    command_name: ?[]const u8,
    state: jobs.RunState,
    exit_code: ?i32,
    origin: jobs.Origin,
    branch: ?[]const u8,
    commit: ?[]const u8,
    proposal: ?u32,
    author: Author,
    started_at: []const u8,
    finished_at: ?[]const u8,
};

/// A job of a trigger, as a proposal and the overview show it.
pub const JobView = struct {
    id: u32,
    state: jobs.JobState,
    proposal: ?u32,
    commit: ?[]const u8,
    /// Why it stopped before its commands.
    note: ?[]const u8,
    runs: []const struct { id: u32, name: []const u8, state: jobs.RunState, exit_code: ?i32 },
    created_at: []const u8,
    finished_at: ?[]const u8,
};

pub fn list(app: *App) ![]const u8 {
    try running.refreshStale(app);
    const all = try commands.list(&app.db, app.arena);
    const views = try app.arena.alloc(CommandView, all.len);
    for (all, views) |command, *command_view| command_view.* = try viewCommand(app, command);
    return json.text(app.arena, .{ .commands = views, .max_count = commands.max_count });
}

pub fn view(app: *App, name: []const u8) ![]const u8 {
    try running.refreshStale(app);
    const command = try commands.get(&app.db, app.arena, name);
    const entries = try jobs.listRunsOf(&app.db, app.arena, command.id, listed_runs);
    const runs = try app.arena.alloc(RunView, entries.len);
    for (entries, runs) |entry, *run_view| run_view.* = try viewRun(app, entry);
    return json.text(app.arena, .{ .command = try viewCommand(app, command), .runs = runs });
}

fn viewCommand(app: *App, command: commands.Command) !CommandView {
    var triggers: std.ArrayList(commands.Trigger) = .empty;
    for (std.enums.values(commands.Trigger)) |trigger| {
        for (try commands.listTrigger(&app.db, app.arena, trigger)) |other| {
            if (other.id == command.id) try triggers.append(app.arena, trigger);
        }
    }
    const last = try jobs.listRunsOf(&app.db, app.arena, command.id, 1);
    return .{
        .id = command.id,
        .name = command.name,
        .line = command.line,
        .dir = command.dir,
        .env_files = try commands.listEnvFiles(&app.db, app.arena, command.id),
        .env = try commands.listEnv(&app.db, app.arena, command.id),
        .is_shortcut = command.is_shortcut,
        .triggers = triggers.items,
        .last_run = if (last.len > 0) try viewRun(app, last[0]) else null,
    };
}

fn viewRun(app: *App, entry: jobs.RunEntry) !RunView {
    const current = if (entry.run.command_id) |id| try commands.getById(&app.db, app.arena, id) else null;
    return .{
        .id = entry.run.id,
        .name = entry.run.name,
        .line = entry.run.line,
        .command_name = if (current) |command| command.name else null,
        .state = entry.run.state,
        .exit_code = entry.run.exit_code,
        .origin = entry.origin,
        .branch = entry.branch,
        .commit = entry.commit,
        .proposal = entry.proposal_id,
        .author = entry.author,
        .started_at = entry.run.started_at,
        .finished_at = entry.run.finished_at,
    };
}

pub fn viewJob(app: *App, job: jobs.Job) !JobView {
    const runs = try jobs.listRuns(&app.db, app.arena, job.id);
    const views = try app.arena.alloc(std.meta.Elem(@FieldType(JobView, "runs")), runs.len);
    for (runs, views) |run, *run_view| run_view.* = .{ .id = run.id, .name = run.name, .state = run.state, .exit_code = run.exit_code };
    return .{
        .id = job.id,
        .state = job.state,
        .proposal = job.proposal_id,
        .commit = job.commit,
        .note = job.note,
        .runs = views,
        .created_at = job.created_at,
        .finished_at = job.finished_at,
    };
}

/// A run with its log.
pub fn viewRunWithLog(app: *App, id: u32) ![]const u8 {
    try running.refreshStale(app);
    const entry = try jobs.getRunEntry(&app.db, app.arena, id);
    return json.text(app.arena, .{ try viewRun(app, entry), .{ .log = try running.readLog(app, entry.run) } });
}

pub const Body = struct {
    name: ?[]const u8 = null,
    line: ?[]const u8 = null,
    dir: ?[]const u8 = null,
    envFiles: ?[]const []const u8 = null,
    env: ?[]const commands.EnvVar = null,
    isShortcut: ?bool = null,
};

fn fieldsOf(body: Body) commands.Fields {
    return .{
        .name = body.name,
        .line = body.line,
        .dir = body.dir,
        .env_files = body.envFiles,
        .env = body.env,
        .is_shortcut = body.isShortcut,
    };
}

pub fn create(app: *App, body: Body) ![]const u8 {
    const id = try running.save(app, null, fieldsOf(body));
    return json.text(app.arena, try viewCommand(app, try commands.getById(&app.db, app.arena, id)));
}

pub fn change(app: *App, name: []const u8, body: Body) ![]const u8 {
    const command = try commands.get(&app.db, app.arena, name);
    _ = try running.save(app, command, fieldsOf(body));
    return json.text(app.arena, try viewCommand(app, try commands.getById(&app.db, app.arena, command.id)));
}

pub fn delete(app: *App, name: []const u8) ![]const u8 {
    try running.remove(app, try commands.get(&app.db, app.arena, name));
    return list(app);
}

pub const StartBody = struct { branch: ?[]const u8 = null };

/// Runs a command on the newest commit of a branch: the base branch if none.
pub fn start(app: *App, name: []const u8, body: StartBody) ![]const u8 {
    const command = try commands.get(&app.db, app.arena, name);
    const branch = body.branch orelse try app.baseBranch();
    const run_id = try running.startCommand(app, command, if (body.branch == null) .shortcut else .branch, branch);
    return viewRunWithLog(app, run_id);
}

pub fn cancel(app: *App, id: u32) ![]const u8 {
    try running.cancelRun(app, id);
    return viewRunWithLog(app, id);
}

pub fn viewTriggers(app: *App) ![]const u8 {
    try running.refreshStale(app);
    const latest = try jobs.latest(&app.db, app.arena, .after_merge);
    return json.text(app.arena, .{
        .proposal_check = .{
            .commands = try namesOf(app, .proposal_check),
            .is_required = try commands.isCheckRequired(&app.db, app.arena),
        },
        .after_merge = .{
            .commands = try namesOf(app, .after_merge),
            .latest = if (latest) |job| try viewJob(app, job) else null,
        },
    });
}

fn namesOf(app: *App, trigger: commands.Trigger) ![]const []const u8 {
    const list_of = try commands.listTrigger(&app.db, app.arena, trigger);
    const names = try app.arena.alloc([]const u8, list_of.len);
    for (list_of, names) |command, *name| name.* = command.name;
    return names;
}

pub const TriggerBody = struct { commands: ?[]const []const u8 = null, isRequired: ?bool = null };

pub fn changeTrigger(app: *App, trigger: commands.Trigger, body: TriggerBody) ![]const u8 {
    try app.begin();
    if (body.commands) |names| {
        const ids = try app.arena.alloc(u32, names.len);
        for (names, ids) |name, *id| id.* = (try commands.get(&app.db, app.arena, name)).id;
        try commands.setTrigger(&app.db, app.arena, trigger, ids);
    }
    if (body.isRequired) |value| {
        if (trigger != .proposal_check) return app.db.refuse(error.InvalidRequest, "only Proposal Check can be required", .{});
        try commands.setCheckRequired(&app.db, value);
    }
    try app.commit();
    return viewTriggers(app);
}
