//! Events of proposals: which triggers they match, and starting the jobs of those
//! triggers.

const std = @import("std");
const App = @import("app.zig").App;
const db_mod = @import("db.zig");
const git = @import("git.zig");
const glob = @import("glob.zig");
const running = @import("running.zig");

const Allocator = std.mem.Allocator;
const items = db_mod.items;
const jobs = db_mod.jobs;
const proposals = db_mod.proposals;
const triggers = db_mod.triggers;
const Event = triggers.Event;
const Trigger = triggers.Trigger;

/// One event, with what the patterns of the triggers match.
const Occasion = struct {
    event: Event,
    proposal_id: u32,
    /// The proposal's branch.
    branch: ?[]const u8,
    /// What the branch patterns match: the base branch of the proposal.
    target: []const u8,
    /// What the jobs run.
    commit: []const u8,
    /// The changed files are from this commit to `changed_to`; all files of
    /// `changed_to` if null.
    changed_from: ?[]const u8,
    changed_to: []const u8,
};

/// Adds a trigger, or changes `old` by the fields that are set. Returns its id.
pub fn save(app: *App, old: ?Trigger, fields: triggers.Fields) !u32 {
    try app.begin();
    const id = if (old) |trigger| blk: {
        try triggers.edit(&app.db, app.arena, trigger.id, fields, app.by);
        break :blk trigger.id;
    } else try triggers.create(&app.db, app.arena, fields, app.by);
    try app.commit();
    return id;
}

/// Makes the triggers named the ones required to merge, and no others.
pub fn require(app: *App, names: []const []const u8) !void {
    try app.begin();
    const ids = try app.arena.alloc(u32, names.len);
    for (names, ids) |name, *id| {
        const trigger = try triggers.find(&app.db, app.arena, name) orelse return app.db.refuse(error.InvalidRequest, "there is no trigger {s}", .{name});
        id.* = trigger.id;
    }
    try triggers.setRequired(&app.db, app.arena, ids);
    try app.commit();
}

pub fn remove(app: *App, trigger: Trigger) !void {
    try app.begin();
    try triggers.delete(&app.db, app.arena, trigger.id, app.by.at);
    try app.commit();
}

/// Which triggers on `proposal` start.
pub const Start = enum {
    /// Those that did not run on the newest commit yet.
    new,
    /// All that match, such as after the base branch changed.
    again,
    /// All that match; none is refused.
    forced,
};

/// Starts the jobs of the triggers on `event` that match a proposal: `proposal`,
/// `approved`, `merged` (on `commit`, the merge) and `closed`. Returns the names of
/// the triggers. Only `closed` runs on a deleted proposal, as deleting an open one
/// closes it.
pub fn startOfProposal(app: *App, id: u32, event: Event, commit: ?[]const u8, start: Start) ![]const []const u8 {
    const is_forced = start == .forced;
    const item = if (event == .closed)
        try items.get(&app.db, app.arena, id)
    else
        try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const is_finished_event = event == .merged or event == .closed;
    const is_closed = item.state == .closed;
    const occasion = if (is_closed != is_finished_event) null else try proposalOccasion(app, id, event, commit);
    const found = occasion orelse {
        if (!is_forced) return &.{};
        if (is_closed) return items.refuseState(&app.db, item, "it is closed");
        return app.db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    };
    try app.begin();
    const plan = try planJobs(app, found, start == .new);
    if (is_forced and plan.names.len == 0) {
        app.db.rollback();
        app.releaseLock();
        return app.db.refuse(error.InvalidState, "no trigger on proposal matches #{d}: see `lh trigger list`", .{id});
    }
    try app.commit();
    try plan.start(app);
    return plan.names;
}

fn proposalOccasion(app: *App, id: u32, event: Event, commit: ?[]const u8) !?Occasion {
    const proposal = try proposals.get(&app.db, app.arena, id);
    const commits = try app.commitsOf(id) orelse return null;
    return .{
        .event = event,
        .proposal_id = id,
        .branch = proposal.branch,
        .target = proposal.base_branch,
        .commit = commit orelse commits.head,
        .changed_from = commits.base,
        .changed_to = commits.head,
    };
}

/// Refuses to merge unless each required trigger on `proposal` that matches
/// succeeded at the newest commit. Belongs in a transaction.
pub fn checkRequired(app: *App, id: u32, commits: items.Commits) !void {
    var required: std.ArrayList(Trigger) = .empty;
    for (try triggers.listOf(&app.db, app.arena, .proposal)) |trigger| {
        if (trigger.is_required) try required.append(app.arena, trigger);
    }
    if (required.items.len == 0) return;
    const proposal = try proposals.get(&app.db, app.arena, id);
    const occasion: Occasion = .{
        .event = .proposal,
        .proposal_id = id,
        .branch = proposal.branch,
        .target = proposal.base_branch,
        .commit = commits.head,
        .changed_from = commits.base,
        .changed_to = commits.head,
    };
    try triggers.checkPassed(&app.db, app.arena, id, commits.head, try matching(app, occasion, required.items));
}

/// What `lh serve` does when the branches may have moved: notes the heads, and
/// starts `proposal` for the draft or open proposal of each branch whose head
/// moved since it last looked. The first look only notes the heads.
/// Writes nothing when no head moved, so that it does not wake the watcher of
/// `lh serve` again.
pub fn watchBranches(app: *App) !void {
    const heads = try listBranchHeads(app);
    const known = try triggers.listHeads(&app.db, app.arena);
    var moved: std.ArrayList(triggers.Head) = .empty;
    for (heads) |head| {
        for (known) |old| {
            if (std.mem.eql(u8, old.name, head.name) and std.mem.eql(u8, old.commit, head.commit)) break;
        } else try moved.append(app.arena, head);
    }
    var gone: std.ArrayList([]const u8) = .empty;
    for (known) |old| {
        for (heads) |head| {
            if (std.mem.eql(u8, old.name, head.name)) break;
        } else try gone.append(app.arena, old.name);
    }
    if (moved.items.len == 0 and gone.items.len == 0) return;
    try app.begin();
    for (moved.items) |head| try triggers.setHead(&app.db, head.name, head.commit);
    for (gone.items) |name| try triggers.deleteHead(&app.db, name);
    try app.commit();
    if (known.len == 0) return;
    for (moved.items) |head| {
        const id = try proposals.findOpen(&app.db, app.arena, head.name) orelse continue;
        if ((try items.get(&app.db, app.arena, id)).is_deleted) continue;
        _ = try startOfProposal(app, id, .proposal, null, .new);
    }
}

fn listBranchHeads(app: *App) ![]triggers.Head {
    const output = try git.runOrFail(app.arena, app.io, &.{ "for-each-ref", "--format=%(objectname) %(refname)", "refs/heads/" });
    var heads: std.ArrayList(triggers.Head) = .empty;
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        const ref = line[space + 1 ..];
        if (!std.mem.startsWith(u8, ref, "refs/heads/")) continue;
        try heads.append(app.arena, .{ .name = ref["refs/heads/".len..], .commit = line[0..space] });
    }
    return heads.items;
}

/// Jobs made in a transaction, to start once it is committed.
const Plan = struct {
    names: []const []const u8,
    /// The processes of the jobs that were cancelled.
    stopped: []const i32,
    launched: []const u32,

    fn start(plan: Plan, app: *App) !void {
        for (plan.stopped) |pid| running.stop(pid);
        for (plan.launched) |id| try running.launch(app, id);
    }
};

/// Makes a job for each trigger that matches. On `proposal` it cancels the job of
/// the same proposal; on `merged`, the job waits for the one that runs, and one
/// that waited gives way. Belongs in a transaction.
fn planJobs(app: *App, occasion: Occasion, skips_done: bool) !Plan {
    try running.refreshStale(app);
    var names: std.ArrayList([]const u8) = .empty;
    var stopped: std.ArrayList(i32) = .empty;
    var launched: std.ArrayList(u32) = .empty;
    for (try matching(app, occasion, try triggers.listOf(&app.db, app.arena, occasion.event))) |trigger| {
        if (skips_done and occasion.event == .proposal) if (try jobs.latestOf(&app.db, app.arena, trigger.id, .proposal, occasion.proposal_id)) |job| {
            if (std.mem.eql(u8, job.commit orelse "", occasion.commit)) continue;
        };
        var waits = false;
        switch (occasion.event) {
            .proposal => for (try jobs.listActiveOf(&app.db, app.arena, trigger.id, .proposal, occasion.proposal_id)) |old| {
                try stopped.appendSlice(app.arena, try jobs.cancel(&app.db, app.arena, old.id, app.by.at));
            },
            .merged => for (try jobs.listActiveOf(&app.db, app.arena, trigger.id, .merged, null)) |old| switch (old.state) {
                .waiting => _ = try jobs.cancel(&app.db, app.arena, old.id, app.by.at),
                else => waits = true,
            },
            .approved, .closed => {},
        }
        const commands = try triggers.listCommands(&app.db, app.arena, trigger.id);
        const command_ids = try app.arena.alloc(u32, commands.len);
        for (commands, command_ids) |command, *id| id.* = command.id;
        const job_id = try jobs.create(&app.db, .{
            .origin = .trigger,
            .trigger = trigger,
            .event = occasion.event,
            .command_ids = command_ids,
            .proposal_id = occasion.proposal_id,
            .branch = occasion.branch,
            .commit = occasion.commit,
            .worktree = try running.freeWorktree(app),
        }, app.by);
        // So a job that waits has a run to cancel.
        _ = try jobs.addRun(&app.db, app.arena, job_id, 0, commands[0], app.by.at);
        try names.append(app.arena, trigger.name);
        if (!waits) try launched.append(app.arena, job_id);
    }
    return .{ .names = names.items, .stopped = stopped.items, .launched = launched.items };
}

/// The triggers among `candidates` whose branch and path patterns match.
fn matching(app: *App, occasion: Occasion, candidates: []const Trigger) ![]const Trigger {
    var found: std.ArrayList(Trigger) = .empty;
    var changed: ?[]const []const u8 = null;
    for (candidates) |trigger| {
        if (!try glob.matches(app.arena, try triggers.listPatterns(&app.db, app.arena, trigger.id, .branch), occasion.target)) continue;
        const paths = try triggers.listPatterns(&app.db, app.arena, trigger.id, .path);
        if (paths.len > 0) {
            const files = changed orelse try listChanged(app, occasion.changed_from, occasion.changed_to);
            changed = files;
            if (!try glob.matchesAny(app.arena, paths, files)) continue;
        }
        try found.append(app.arena, trigger);
    }
    return found.items;
}

/// The files that differ from `from` to `to`, both sides of a rename; all files
/// of `to` if `from` is null.
fn listChanged(app: *App, from: ?[]const u8, to: []const u8) ![]const []const u8 {
    const output = if (from) |commit|
        try git.runOrFail(app.arena, app.io, &.{ "diff", "--name-only", "--no-renames", "-z", commit, to, "--" })
    else
        try git.runOrFail(app.arena, app.io, &.{ "ls-tree", "-r", "--name-only", "-z", to });
    var files: std.ArrayList([]const u8) = .empty;
    var names = std.mem.splitScalar(u8, output, 0);
    while (names.next()) |name| if (name.len > 0) try files.append(app.arena, name);
    return files.items;
}
