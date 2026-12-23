//! Merging a proposal: in git, in the database, and its branch and issues afterwards.

const std = @import("std");
const App = @import("app.zig").App;
const branches = @import("branches.zig");
const db_mod = @import("db.zig");
const running = @import("running.zig");
const triggering = @import("triggering.zig");

const items = db_mod.items;
const proposals = db_mod.proposals;

pub const Options = struct {
    /// The commit the user saw. Null skips the check.
    seen: ?[]const u8 = null,
    is_squash: bool,
    keeps_issues: bool,
    deletes_branch: bool,
};

pub const Result = struct {
    branch: []const u8,
    base_branch: []const u8,
    commit: []const u8,
    closed_issues: []const u32,
    /// Why the branch was kept although it should be deleted.
    kept_branch_reason: ?[]const u8,
};

/// Belongs in a transaction of `app`.
pub fn merge(app: *App, id: u32, options: Options) !Result {
    const db = &app.db;
    const item = try items.getLiveOf(db, app.arena, id, .proposal);
    if (!proposals.isReady(item)) return items.refuseState(db, item, "only an open proposal that is not a draft can be merged");
    try proposals.checkNotPublished(db, app.arena, id);
    const proposal = try proposals.get(db, app.arena, id);
    const branch = proposal.branch orelse return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    const commits = try app.commitsOf(id) orelse return db.refuse(error.InvalidState, "the branch {s} is gone", .{branch});
    try checkSeen(app, branch, options.seen, commits.head);
    try running.refreshStale(app);
    for (std.enums.values(Condition)) |condition| try check(app, id, condition, commits);

    const base = try baseTip(app, proposal.base_branch);
    const tree = switch (try branches.tryMerge(app.arena, app.io, base, commits.head)) {
        .clean => |tree| tree,
        .conflicts => |paths| return db.refuse(error.MergeConflict, "{s} conflicts with {s} in {s}: run `lh pr update {d}`", .{
            branch, proposal.base_branch, try std.mem.join(app.arena, ", ", paths), id,
        }),
    };
    const message = try std.fmt.allocPrint(app.arena, "Merge proposal#{d}: {s}", .{ id, item.title });
    const parents: []const []const u8 = &.{ base, commits.head };
    const merge_commit = try branches.commitTree(app.arena, app.io, tree, if (options.is_squash) parents[0..1] else parents, message);
    try advance(app, proposal.base_branch, base, merge_commit);

    try proposals.recordMerge(db, id, commits, merge_commit, app.by);
    return .{
        .branch = branch,
        .base_branch = proposal.base_branch,
        .commit = merge_commit,
        .closed_issues = if (options.keeps_issues) &.{} else try proposals.closeFinishedIssues(db, app.arena, id, app.by),
        .kept_branch_reason = if (options.deletes_branch) try deleteBranch(app, id, branch, proposal.base_branch, commits.head) else null,
    };
}

/// What an open proposal that is not a draft needs for a merge, besides a branch
/// without conflicts.
const Condition = enum { approval, resolved_comments, passed_triggers, clean_branch, clean_base };

fn check(app: *App, id: u32, condition: Condition, commits: items.Commits) !void {
    const proposal = try proposals.get(&app.db, app.arena, id);
    switch (condition) {
        .approval => try proposals.checkApproved(&app.db, app.arena, id, commits.head),
        .resolved_comments => if (app.config.require_resolved) try proposals.checkResolved(&app.db, app.arena, id),
        .passed_triggers => try triggering.checkRequired(app, id, commits),
        .clean_branch => if (proposal.branch) |branch| try checkClean(app, branch),
        .clean_base => try checkClean(app, proposal.base_branch),
    }
}

pub const Blocker = struct {
    code: enum { not_approved, unresolved_comments, check_not_passed, uncommitted_changes },
    message: []const u8,
};

/// Each condition that `merge` would refuse now.
pub fn listBlockers(app: *App, id: u32, commits: items.Commits) ![]const Blocker {
    var blockers: std.ArrayList(Blocker) = .empty;
    for (std.enums.values(Condition)) |condition| check(app, id, condition, commits) catch |err| try blockers.append(app.arena, .{
        .code = switch (err) {
            error.NotApproved => .not_approved,
            error.UnresolvedComments => .unresolved_comments,
            error.CheckNotPassed => .check_not_passed,
            error.UncommittedChanges => .uncommitted_changes,
            else => return err,
        },
        .message = try app.arena.dupe(u8, app.db.refusal),
    });
    return blockers.items;
}

/// Refuses if the branch moved after the user saw the commit `seen`.
pub fn checkSeen(app: *App, branch: []const u8, seen: ?[]const u8, head: []const u8) !void {
    const commit = seen orelse return;
    if (!std.mem.eql(u8, commit, head)) return app.db.refuse(error.StaleCommit, "{s} has newer commits", .{branch});
}

pub fn checkClean(app: *App, branch: []const u8) !void {
    const worktree = try branches.dirtyWorktree(app.arena, app.io, branch) orelse return;
    return app.db.refuse(error.UncommittedChanges, "{s} has uncommitted changes in {s}: commit or stash them first", .{ branch, worktree });
}

pub fn baseTip(app: *App, base_branch: []const u8) ![]const u8 {
    return try branches.tip(app.arena, app.io, base_branch) orelse
        app.db.refuse(error.InvalidState, "base branch {s} does not exist", .{base_branch});
}

/// Moves a branch to a commit made from it.
pub fn advance(app: *App, branch: []const u8, old: []const u8, new: []const u8) !void {
    const reason = try branches.advance(app.arena, app.io, branch, old, new) orelse return;
    return app.db.refuse(error.UncommittedChanges, "cannot update {s}: {s}", .{ branch, reason });
}

/// Returns why the branch was kept, or null.
fn deleteBranch(app: *App, id: u32, branch: []const u8, base_branch: []const u8, head: []const u8) !?[]const u8 {
    for (try proposals.listInto(&app.db, app.arena, branch)) |other| {
        return try std.fmt.allocPrint(app.arena, "#{d} merges into it", .{other.id});
    }
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    const kept_reason = try branches.deleteMerged(app.arena, app.io, root, branch, base_branch, head);
    if (kept_reason == null) try items.addEvent(&app.db, id, .{ .kind = .branch_deleted, .detail = branch }, app.by);
    return kept_reason;
}
