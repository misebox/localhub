//! Updating a proposal: merging its base branch into its branch.

const std = @import("std");
const App = @import("app.zig").App;
const branches = @import("branches.zig");
const db_mod = @import("db.zig");
const merging = @import("merging.zig");

const items = db_mod.items;
const proposals = db_mod.proposals;

pub const Outcome = union(enum) {
    /// The branch had every commit of the base branch.
    up_to_date,
    /// The new tip of the branch.
    merged: []const u8,
    /// The files with conflicts. Nothing changed.
    conflicts: []const []const u8,
};

pub const Result = struct {
    branch: []const u8,
    base_branch: []const u8,
    outcome: Outcome,
};

/// Merges the base branch into the branch of an open proposal, also without a
/// worktree. Changes nothing when they conflict. `seen` is the commit the user saw;
/// null skips the check. Belongs in a transaction of `app`.
pub fn update(app: *App, id: u32, seen: ?[]const u8) !Result {
    const db = &app.db;
    const item = try items.getLiveOf(db, app.arena, id, .proposal);
    if (item.state == .closed) return items.refuseState(db, item, "only an open proposal can be updated");
    const proposal = try proposals.get(db, app.arena, id);
    const branch = proposal.branch orelse return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    const commits = try app.commitsOf(id) orelse return db.refuse(error.InvalidState, "the branch {s} is gone", .{branch});
    try merging.checkSeen(app, branch, seen, commits.head);
    try merging.checkClean(app, branch);
    const base = try merging.baseTip(app, proposal.base_branch);
    var result: Result = .{ .branch = branch, .base_branch = proposal.base_branch, .outcome = .up_to_date };
    if (!commits.isBehind(base)) return result;

    // Like `git merge`: a branch without commits of its own moves to the base.
    const new = if (std.mem.eql(u8, commits.base, commits.head)) base else switch (try branches.tryMerge(app.arena, app.io, base, commits.head)) {
        .clean => |tree| blk: {
            const message = try std.fmt.allocPrint(app.arena, "Merge {s} into {s}", .{ proposal.base_branch, branch });
            break :blk try branches.commitTree(app.arena, app.io, tree, &.{ commits.head, base }, message);
        },
        .conflicts => |paths| {
            result.outcome = .{ .conflicts = paths };
            return result;
        },
    };
    try merging.advance(app, branch, commits.head, new);
    try items.touch(db, id, app.by);
    result.outcome = .{ .merged = new };
    return result;
}
