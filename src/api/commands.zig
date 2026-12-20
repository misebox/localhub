//! Commands, their runs, and the triggers that run them.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const cleaning = @import("../lib/cleaning.zig");
const db_mod = @import("../lib/db.zig");
const json = @import("../lib/json.zig");
const running = @import("../lib/running.zig");
const triggering = @import("../lib/triggering.zig");

const Author = db_mod.Author;
const commands = db_mod.commands;
const jobs = db_mod.jobs;
const triggers = db_mod.triggers;

/// Runs a command page lists.
const listed_runs = 50;

const CommandView = struct {
    id: u32,
    name: []const u8,
    description: []const u8,
    line: []const u8,
    dir: []const u8,
    env_files: []const []const u8,
    env: []const commands.EnvVar,
    is_shortcut: bool,
    /// The names of the triggers that run it.
    triggers: []const []const u8,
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
    /// The name of the trigger when it ran, if it is of one.
    trigger: ?[]const u8,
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
    /// The name of the trigger when it ran.
    trigger: []const u8,
    event: ?triggers.Event,
    /// Whether it is on `proposal` and its trigger is required now; false once the
    /// trigger is deleted.
    is_required: bool,
    state: jobs.JobState,
    proposal: ?u32,
    branch: ?[]const u8,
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
    return json.text(app.arena, .{ .commands = views });
}

pub fn view(app: *App, name: []const u8) ![]const u8 {
    try running.refreshStale(app);
    const command = try commands.get(&app.db, app.arena, name);
    return json.text(app.arena, .{ .command = try viewCommand(app, command), .runs = try viewRuns(app, command.id, listed_runs) });
}

/// `{ "runs": [...] }`: the newest `limit` runs of a command, or of all.
pub fn listRuns(app: *App, command_id: ?u32, limit: u32) ![]const u8 {
    try running.refreshStale(app);
    return json.text(app.arena, .{ .runs = try viewRuns(app, command_id, limit) });
}

fn viewRuns(app: *App, command_id: ?u32, limit: u32) ![]const RunView {
    const entries = try jobs.listRunsOf(&app.db, app.arena, command_id, limit);
    const runs = try app.arena.alloc(RunView, entries.len);
    for (entries, runs) |entry, *run_view| run_view.* = try viewRun(app, entry);
    return runs;
}

fn viewCommand(app: *App, command: commands.Command) !CommandView {
    const last = try jobs.listRunsOf(&app.db, app.arena, command.id, 1);
    return .{
        .id = command.id,
        .name = command.name,
        .description = command.description,
        .line = command.line,
        .dir = command.dir,
        .env_files = try commands.listEnvFiles(&app.db, app.arena, command.id),
        .env = try commands.listEnv(&app.db, app.arena, command.id),
        .is_shortcut = command.is_shortcut,
        .triggers = try triggers.listNamesWith(&app.db, app.arena, command.id),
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
        .trigger = entry.trigger_name,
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
    const trigger = if (job.trigger_id) |id| try triggers.getById(&app.db, app.arena, id) else null;
    return .{
        .id = job.id,
        .trigger = job.trigger_name orelse "",
        .event = job.event,
        .is_required = job.event == .proposal and if (trigger) |found| found.is_required else false,
        .state = job.state,
        .proposal = job.proposal_id,
        .branch = job.branch,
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
    description: ?[]const u8 = null,
};

fn fieldsOf(body: Body) commands.Fields {
    return .{
        .name = body.name,
        .description = body.description,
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

pub const CleanBody = struct { cache: bool = false };

/// Removes the files git ignores from the idle run worktrees, and empties the
/// cache with `cache`.
pub fn clean(app: *App, body: CleanBody) ![]const u8 {
    return json.text(app.arena, try cleaning.clean(app, body.cache));
}

const TriggerView = struct {
    id: u32,
    name: []const u8,
    events: []const triggers.Event,
    branches: []const []const u8,
    paths: []const []const u8,
    commands: []const []const u8,
    /// Whether the merge settings require it; read only.
    is_required: bool,
};

pub fn viewTriggers(app: *App) ![]const u8 {
    try running.refreshStale(app);
    const all = try triggers.list(&app.db, app.arena);
    const views = try app.arena.alloc(TriggerView, all.len);
    var base_jobs: std.ArrayList(JobView) = .empty;
    const base = try app.findBaseBranch();
    for (all, views) |trigger, *trigger_view| {
        trigger_view.* = try viewTrigger(app, trigger);
        if (std.mem.findScalar(triggers.Event, trigger_view.events, .merged) == null) continue;
        const name = base orelse continue;
        if (try jobs.latestOnBase(&app.db, app.arena, trigger.id, name)) |job| try base_jobs.append(app.arena, try viewJob(app, job));
    }
    return json.text(app.arena, .{ .triggers = views, .base_jobs = base_jobs.items, .max_count = triggers.max_count });
}

/// `{ "trigger": {...} }`, as one of GET /api/triggers.
pub fn viewOneTrigger(app: *App, name: []const u8) ![]const u8 {
    return json.text(app.arena, .{ .trigger = try viewTrigger(app, try triggers.get(&app.db, app.arena, name)) });
}

fn viewTrigger(app: *App, trigger: triggers.Trigger) !TriggerView {
    const list_of = try triggers.listCommands(&app.db, app.arena, trigger.id);
    const names = try app.arena.alloc([]const u8, list_of.len);
    for (list_of, names) |command, *name| name.* = command.name;
    return .{
        .id = trigger.id,
        .name = trigger.name,
        .events = try triggers.listEvents(&app.db, app.arena, trigger.id),
        .branches = try triggers.listPatterns(&app.db, app.arena, trigger.id, .branch),
        .paths = try triggers.listPatterns(&app.db, app.arena, trigger.id, .path),
        .commands = names,
        .is_required = trigger.is_required,
    };
}

pub const TriggerBody = struct {
    name: ?[]const u8 = null,
    events: ?[]const triggers.Event = null,
    branches: ?[]const []const u8 = null,
    paths: ?[]const []const u8 = null,
    commands: ?[]const []const u8 = null,
};

fn triggerFieldsOf(app: *App, body: TriggerBody) !triggers.Fields {
    const ids = if (body.commands) |names| blk: {
        const found = try app.arena.alloc(u32, names.len);
        for (names, found) |name, *id| id.* = (try commands.get(&app.db, app.arena, name)).id;
        break :blk found;
    } else null;
    return .{
        .name = body.name,
        .events = body.events,
        .branches = body.branches,
        .paths = body.paths,
        .command_ids = ids,
    };
}

pub fn createTrigger(app: *App, body: TriggerBody) ![]const u8 {
    _ = try triggering.save(app, null, try triggerFieldsOf(app, body));
    return viewTriggers(app);
}

pub fn changeTrigger(app: *App, name: []const u8, body: TriggerBody) ![]const u8 {
    const trigger = try triggers.get(&app.db, app.arena, name);
    _ = try triggering.save(app, trigger, try triggerFieldsOf(app, body));
    return viewTriggers(app);
}

pub fn deleteTrigger(app: *App, name: []const u8) ![]const u8 {
    try triggering.remove(app, try triggers.get(&app.db, app.arena, name));
    return viewTriggers(app);
}
