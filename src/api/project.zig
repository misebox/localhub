//! What belongs to the whole project: settings, branches, policy, templates and memory.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const branches_mod = @import("../lib/branches.zig");
const Commit = @import("repository.zig").Commit;
const commits = @import("../lib/commits.zig");
const config = @import("../lib/config.zig");
const creating = @import("../lib/creating.zig");
const db_mod = @import("../lib/db.zig");
const git = @import("../lib/git.zig");
const json = @import("../lib/json.zig");
const markdown = @import("../lib/markdown.zig");
const patterns = @import("../lib/patterns.zig");
const policy = @import("../lib/policy.zig");
const publishing = @import("../lib/publishing.zig");
const templates = @import("../lib/templates.zig");
const triggering = @import("../lib/triggering.zig");

const items = db_mod.items;
const proposals = db_mod.proposals;

pub fn viewRepository(app: *App) ![]const u8 {
    return json.text(app.arena, .{
        .name = app.config.repository_name,
        .user_name = app.by.author.name,
        .settings = .{
            .base_branch = try app.findBaseBranch() orelse "",
            .is_base_branch_set = app.config.base_branch.len > 0,
            .require_resolved = app.config.require_resolved,
            .delete_branch_on_merge = app.config.delete_branch_on_merge,
            .required_triggers = try db_mod.triggers.listRequiredNames(&app.db, app.arena),
        },
    });
}

pub const SettingsBody = struct {
    name: ?[]const u8 = null,
    /// "" uses main or master.
    baseBranch: ?[]const u8 = null,
    requireResolved: ?bool = null,
    deleteBranchOnMerge: ?bool = null,
    /// Replaces the triggers required to merge.
    requiredTriggers: ?[]const []const u8 = null,
};

pub fn changeSettings(app: *App, body: SettingsBody) ![]const u8 {
    const change: config.Change = .{
        .repository_name = body.name,
        .base_branch = body.baseBranch,
        .require_resolved = body.requireResolved,
        .delete_branch_on_merge = body.deleteBranchOnMerge,
    };
    if (try change.problem(app.arena, app.io)) |problem| return app.db.refuse(error.InvalidRequest, "{s}", .{problem});
    if (body.requiredTriggers) |names| try triggering.require(app, names);
    app.config = try change.apply(app.arena, app.io);
    return viewRepository(app);
}

const Branch = struct {
    name: []const u8,
    /// What a proposal of it merges into.
    base_branch: []const u8,
    /// The issue it was made for.
    issue: ?items.Ref,
    /// Its draft or open proposal.
    proposal: ?u32,
    last_commit: Commit,
    /// All its proposals, newest first.
    proposals: []const items.Ref,
    /// The issue it was made for, and those of its proposals.
    issues: []const items.Ref,
    is_base: bool,
    /// Why it cannot be deleted; null if it can.
    delete_blocker: ?[]const u8,
};

/// The local branches, the last changed first.
pub fn listBranches(app: *App) ![]const u8 {
    const db = &app.db;
    const arena = app.arena;
    const lines = try git.runOrFail(arena, app.io, &.{
        "for-each-ref", "--sort=-committerdate", "--format=%(refname:lstrip=2)%00%(objectname)%00%(committerdate:unix)%00%(parent)%00%(contents:subject)", "refs/heads",
    });
    const base = try app.findBaseBranch();
    var list: std.ArrayList(Branch) = .empty;
    var rest = std.mem.tokenizeScalar(u8, lines, '\n');
    while (rest.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, 0);
        const name = fields.first();
        const hash = fields.next() orelse continue;
        const time = std.fmt.parseInt(i64, fields.next() orelse "0", 10) catch 0;
        const parents = fields.next() orelse "";
        const subject = fields.rest();
        const issue: ?items.Ref = if (try db_mod.issues.findByBranch(db, arena, name)) |id| try refOf(app, id) else null;
        const found = try proposals.listOfBranch(db, arena, name);
        var issue_refs: std.ArrayList(items.Ref) = .empty;
        if (issue) |own| try issue_refs.append(arena, own);
        const proposal_refs = try arena.alloc(items.Ref, found.len);
        for (found, proposal_refs) |proposal, *ref| {
            ref.* = .{ .id = proposal.id, .title = proposal.title, .state = proposal.state, .mark = proposal.mark };
            for (try proposals.listIssues(db, arena, proposal.id)) |linked| {
                for (issue_refs.items) |known| {
                    if (known.id == linked.id) break;
                } else try issue_refs.append(arena, linked);
            }
        }
        const base_branch = if (base != null) try creating.baseOf(app, name) else "";
        try list.append(arena, .{
            .name = name,
            .base_branch = base_branch,
            .issue = issue,
            .proposal = try proposals.findOpen(db, arena, name),
            .last_commit = try .of(arena, .{ .hash = hash, .time = time, .subject = subject, .is_merge = commits.isMerge(parents) }, false),
            .proposals = proposal_refs,
            .issues = issue_refs.items,
            .is_base = if (base) |base_name| std.mem.eql(u8, base_name, name) else false,
            .delete_blocker = try deleteBlocker(app, name, base_branch, hash),
        });
    }
    return json.text(arena, .{ .branches = list.items });
}

/// The branches of the remote that a pull request of the proposal goes to, for
/// its base on GitHub. No remote: null and no branches.
pub fn listRemoteBranches(app: *App, id: u32) ![]const u8 {
    _ = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const remote = try publishing.findRemote(app, (try proposals.get(&app.db, app.arena, id)).branch);
    return json.text(app.arena, .{
        .remote = if (remote) |found| found.name else null,
        .branches = if (remote) |found| found.branches else &.{},
    });
}

fn refOf(app: *App, id: u32) !items.Ref {
    const item = try items.get(&app.db, app.arena, id);
    var refs = [_]items.Ref{.{ .id = id, .title = item.title, .state = item.state, .mark = item.mark }};
    try db_mod.issues.markWaiting(&app.db, app.arena, &refs);
    return refs[0];
}

/// Why a branch at `head` cannot be deleted, or null. One whose proposal was merged
/// at `head` can; so can one that `base_branch` has whole and no open issue was made
/// for.
fn deleteBlocker(app: *App, name: []const u8, base_branch: []const u8, head: []const u8) !?[]const u8 {
    const db = &app.db;
    const arena = app.arena;
    if (try app.findBaseBranch()) |base| if (std.mem.eql(u8, base, name)) return "it is the base branch";
    if (try proposals.findOpen(db, arena, name)) |id| return try std.fmt.allocPrint(arena, "#{d} is open on it", .{id});
    for (try proposals.listInto(db, arena, name)) |other| return try std.fmt.allocPrint(arena, "#{d} merges into it", .{other.id});
    for (try proposals.listOfBranch(db, arena, name)) |proposal| {
        if (proposal.mark == .merged) if (proposal.head_commit) |merged| if (std.mem.eql(u8, merged, head)) return null;
    }
    if (base_branch.len == 0) return "it is not merged";
    const result = try git.run(arena, app.io, &.{ "merge-base", "--is-ancestor", head, base_branch });
    if (!result.success()) return "it has commits that are not merged";
    if (try db_mod.issues.findByBranch(db, arena, name)) |id| {
        const issue = try items.get(db, arena, id);
        if (issue.state == .open) return try std.fmt.allocPrint(arena, "#{d} is not closed", .{id});
    }
    return null;
}

/// A branch to make, and the branch it starts from; without one, the base branch.
pub const NewBranch = struct { name: []const u8, from: ?[]const u8 = null };

/// Makes a branch at the newest commit of another, without switching to it.
pub fn createBranch(app: *App, new: NewBranch) ![]const u8 {
    if (!try git.isValidBranchName(app.arena, app.io, new.name)) return app.db.refuse(error.InvalidRequest, "{s} is not a valid branch name", .{new.name});
    if (try branches_mod.tip(app.arena, app.io, new.name) != null) return app.db.refuse(error.InvalidRequest, "there is a branch {s} already", .{new.name});
    const from = new.from orelse try app.findBaseBranch() orelse
        return app.db.refuse(error.InvalidRequest, "name the branch to start from: there is no base branch", .{});
    const start = try branches_mod.tip(app.arena, app.io, from) orelse return app.db.refuse(error.NotFound, "there is no branch {s}", .{from});
    _ = try git.runOrFail(app.arena, app.io, &.{ "branch", new.name, start });
    return listBranches(app);
}

/// Deletes a merged branch, with its worktree if lh made it.
pub fn deleteBranch(app: *App, name: []const u8) ![]const u8 {
    const head = try branches_mod.tip(app.arena, app.io, name) orelse return app.db.refuse(error.NotFound, "there is no branch {s}", .{name});
    try app.begin();
    const base_branch = try creating.baseOf(app, name);
    if (try deleteBlocker(app, name, base_branch, head)) |why| return app.db.refuse(error.InvalidState, "cannot delete {s}: {s}", .{ name, why });
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    if (try branches_mod.deleteMerged(app.arena, app.io, root, name, base_branch, head)) |why| {
        return app.db.refuse(error.InvalidState, "cannot delete {s}: {s}", .{ name, why });
    }
    for (try proposals.listOfBranch(&app.db, app.arena, name)) |proposal| {
        if (proposal.mark == .merged) {
            try items.addEvent(&app.db, proposal.id, .{ .kind = .branch_deleted, .detail = name }, app.by);
            break;
        }
    }
    try app.commit();
    return listBranches(app);
}

pub fn viewPolicy(app: *App) ![]const u8 {
    return viewText(app, try policy.read(app.arena, app.io));
}

/// A Markdown text that is edited as a whole, such as the policy.
fn viewText(app: *App, text: []const u8) ![]const u8 {
    return json.text(app.arena, .{
        .body = text,
        .body_html = try markdown.render(app.arena, text, .{ .db = &app.db, .base = app.base }),
        .revision = @as([]const u8, &policy.revisionOf(text)),
    });
}

pub const TextBody = struct { body: []const u8, revision: []const u8 };

pub fn changePolicy(app: *App, body: TextBody) ![]const u8 {
    if (body.body.len > policy.max_size) {
        return app.db.refuse(error.InvalidRequest, "a policy can have {d} KiB at most", .{policy.max_size >> 10});
    }
    if (!try policy.write(app.arena, app.io, body.body, body.revision)) {
        return app.db.refuse(error.EditConflict, "the policy was changed after you opened it", .{});
    }
    return viewPolicy(app);
}

pub fn viewTemplate(app: *App, kind: templates.Kind) ![]const u8 {
    return viewText(app, try templates.fileOf(kind).read(app.arena, app.io));
}

pub fn changeTemplate(app: *App, kind: templates.Kind, body: TextBody) ![]const u8 {
    if (body.body.len > templates.max_size) {
        return app.db.refuse(error.InvalidRequest, "a template can have {d} KiB at most", .{templates.max_size >> 10});
    }
    if (!try templates.fileOf(kind).write(app.arena, app.io, body.body, body.revision)) {
        return app.db.refuse(error.EditConflict, "the template was changed after you opened it", .{});
    }
    return viewTemplate(app, kind);
}

/// The learned patterns, newest first.
pub fn listPatterns(app: *App) ![]const u8 {
    const found = try patterns.parse(app.arena, try patterns.read(app.arena, app.io));
    std.mem.reverse(patterns.Pattern, found);
    return json.text(app.arena, try viewPatterns(app.arena, found));
}

/// `{ "patterns": [...] }` of the API, in the order of `found`.
pub fn viewPatterns(arena: std.mem.Allocator, found: []const patterns.Pattern) !struct { patterns: []const PatternView } {
    const views = try arena.alloc(PatternView, found.len);
    for (views, found) |*view, pattern| {
        view.* = .{ .id = pattern.id, .context = pattern.context, .pattern = pattern.pattern, .added_on = pattern.ts };
    }
    return .{ .patterns = views };
}

pub const PatternView = struct { id: []const u8, context: []const u8, pattern: []const u8, added_on: []const u8 };

/// What POST and PATCH /api/patterns take; PATCH changes only what is sent.
pub const PatternBody = struct { pattern: ?[]const u8 = null, context: ?[]const u8 = null };

pub fn addPattern(app: *App, body: PatternBody) ![]const u8 {
    const text = body.pattern orelse return app.db.refuse(error.InvalidRequest, "the pattern is missing", .{});
    _ = patterns.add(app.arena, app.io, text, body.context orelse "") catch |err| return refusePattern(app, err, "");
    return listPatterns(app);
}

pub fn editPattern(app: *App, id: []const u8, body: PatternBody) ![]const u8 {
    const change: patterns.Change = .{ .pattern = body.pattern, .context = body.context };
    _ = patterns.edit(app.arena, app.io, id, change) catch |err| return refusePattern(app, err, id);
    return listPatterns(app);
}

pub fn forgetPattern(app: *App, id: []const u8) ![]const u8 {
    patterns.forget(app.arena, app.io, id) catch |err| return refusePattern(app, err, id);
    return listPatterns(app);
}

fn refusePattern(app: *App, err: anyerror, id: []const u8) anyerror {
    return switch (err) {
        error.EmptyPattern => app.db.refuse(error.InvalidRequest, "the pattern is empty", .{}),
        error.PatternNotFound => app.db.refuse(error.NotFound, "pattern {s} not found", .{id}),
        else => err,
    };
}
