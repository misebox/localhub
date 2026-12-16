//! Shows and resolves the conflicts of a proposal with its base branch.

const std = @import("std");
const Context = @import("context.zig").Context;
const Commit = @import("repository.zig").Commit;
const branches = @import("../lib/branches.zig");
const commits_mod = @import("../lib/commits.zig");
const conflicts_mod = @import("../lib/conflicts.zig");
const db_mod = @import("../lib/db.zig");
const diff = @import("../lib/diff.zig");
const diffs = @import("diffs.zig");
const json = @import("../lib/json.zig");
const merging = @import("../lib/merging.zig");

const items = db_mod.items;

pub const Body = struct {
    headCommit: []const u8,
    baseCommit: []const u8,
    files: []const conflicts_mod.Resolution,
};

/// The two sides of the merge.
const Sides = struct {
    branch: []const u8,
    base_branch: []const u8,
    head: []const u8,
    base: []const u8,
};

const FileView = struct {
    path: []const u8,
    kind: @FieldType(conflicts_mod.File, "kind"),
    segments: []const conflicts_mod.Segment,
    deleted_by: ?conflicts_mod.Side,
    /// The commits of each side that changed the file.
    branch_commits: []const Commit,
    base_commits: []const Commit,
};

pub fn view(context: Context, id: u32) ![]const u8 {
    const app = context.app;
    const sides = try readSides(context, id);
    const found = try conflicts_mod.find(app, context.cache, sides.base, sides.head);
    const views = try app.arena.alloc(FileView, found.files.len);
    for (found.files, views) |file, *file_view| file_view.* = .{
        .path = file.path,
        .kind = file.kind,
        .segments = file.segments,
        .deleted_by = file.deleted_by,
        .branch_commits = try listChanges(context, sides.base, sides.head, file.path),
        .base_commits = try listChanges(context, sides.head, sides.base, file.path),
    };
    return json.text(app.arena, .{ .head_commit = sides.head, .base_commit = sides.base, .files = views });
}

/// What the resolution changes in the files of the branch. Commits nothing.
pub fn preview(context: Context, id: u32, body: Body) ![]const u8 {
    const app = context.app;
    const sides = try readSides(context, id);
    const found = try readConflicts(context, sides, body);
    const tree = try conflicts_mod.resolve(app, found, body.files);
    var changed: std.ArrayList(diff.File) = .empty;
    for (try diffs.read(context, sides.head, tree, &.{})) |file| {
        if (isIn(found, file.path) or isIn(found, file.old_path orelse "")) try changed.append(app.arena, file);
    }
    return json.text(app.arena, .{ .files = try diffs.view(context, changed.items, tree) });
}

/// Adds the merge commit to the branch. Belongs in a transaction.
pub fn resolve(context: Context, id: u32, body: Body) !void {
    const app = context.app;
    const sides = try readSides(context, id);
    const found = try readConflicts(context, sides, body);
    try merging.checkClean(app, sides.branch);
    const tree = try conflicts_mod.resolve(app, found, body.files);
    const message = try std.fmt.allocPrint(app.arena, "Merge {s} into {s}", .{ sides.base_branch, sides.branch });
    const commit = try branches.commitTree(app.arena, app.io, tree, &.{ sides.head, sides.base }, message);
    try merging.advance(app, sides.branch, sides.head, commit);
    try items.touch(&app.db, id, app.by);
}

fn readSides(context: Context, id: u32) !Sides {
    const app = context.app;
    const item = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    if (item.state.isFinished()) return app.db.refuse(error.InvalidState, "#{d} is {t}", .{ id, item.state });
    const proposal = try db_mod.proposals.get(&app.db, app.arena, id);
    const branch = proposal.branch orelse return app.db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    return .{
        .branch = branch,
        .base_branch = proposal.base_branch,
        .head = try branches.tip(app.arena, app.io, branch) orelse
            return app.db.refuse(error.InvalidState, "the branch {s} is gone", .{branch}),
        .base = try merging.baseTip(app, proposal.base_branch),
    };
}

/// The conflicts, if the user saw the newest commits of both sides.
fn readConflicts(context: Context, sides: Sides, body: Body) !conflicts_mod.Conflicts {
    try merging.checkSeen(context.app, sides.branch, body.headCommit, sides.head);
    try merging.checkSeen(context.app, sides.base_branch, body.baseCommit, sides.base);
    const found = try conflicts_mod.find(context.app, context.cache, sides.base, sides.head);
    if (found.files.len == 0) return context.app.db.refuse(error.InvalidState, "there is no conflict", .{});
    return found;
}

fn isIn(conflicts: conflicts_mod.Conflicts, path: []const u8) bool {
    for (conflicts.files) |file| if (std.mem.eql(u8, file.path, path)) return true;
    return false;
}

/// The commits of `side` that changed the file and that `other` does not have.
fn listChanges(context: Context, other: []const u8, side: []const u8, path: []const u8) ![]const Commit {
    const app = context.app;
    const pattern = try std.fmt.allocPrint(app.arena, ":(top,literal){s}", .{path});
    return Commit.all(app.arena, try commits_mod.log(app.arena, app.io, &.{ side, "--not", other }, &.{pattern}));
}
