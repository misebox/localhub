//! What belongs to the whole project: settings, branches, policy and memory.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const config = @import("../lib/config.zig");
const creating = @import("../lib/creating.zig");
const db_mod = @import("../lib/db.zig");
const git = @import("../lib/git.zig");
const json = @import("../lib/json.zig");
const markdown = @import("../lib/markdown.zig");
const patterns = @import("../lib/patterns.zig");
const policy = @import("../lib/policy.zig");

const items = db_mod.items;

pub fn viewRepository(app: *App) ![]const u8 {
    return json.text(app.arena, .{
        .name = app.config.repository_name,
        .user_name = app.by.author.name,
        .settings = .{
            .base_branch = try app.findBaseBranch() orelse "",
            .is_base_branch_set = app.config.base_branch.len > 0,
            .require_resolved = app.config.require_resolved,
            .delete_branch_on_merge = app.config.delete_branch_on_merge,
        },
    });
}

pub const SettingsBody = struct {
    name: ?[]const u8 = null,
    /// "" uses main or master.
    baseBranch: ?[]const u8 = null,
    requireResolved: ?bool = null,
    deleteBranchOnMerge: ?bool = null,
};

pub fn changeSettings(app: *App, body: SettingsBody) ![]const u8 {
    const change: config.Change = .{
        .repository_name = body.name,
        .base_branch = body.baseBranch,
        .require_resolved = body.requireResolved,
        .delete_branch_on_merge = body.deleteBranchOnMerge,
    };
    if (try change.problem(app.arena, app.io)) |problem| return app.db.refuse(error.InvalidRequest, "{s}", .{problem});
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
};

/// The local branches, the last changed first.
pub fn listBranches(app: *App) ![]const u8 {
    const db = &app.db;
    const arena = app.arena;
    const names = try git.runOrFail(arena, app.io, &.{ "for-each-ref", "--sort=-committerdate", "--format=%(refname:lstrip=2)", "refs/heads" });
    const has_base = try app.findBaseBranch() != null;
    var branches: std.ArrayList(Branch) = .empty;
    var rest = std.mem.tokenizeScalar(u8, names, '\n');
    while (rest.next()) |name| {
        const issue: ?items.Ref = if (try db_mod.issues.findByBranch(db, arena, name)) |id| blk: {
            const item = try items.get(db, arena, id);
            break :blk .{ .id = id, .title = item.title, .state = item.state };
        } else null;
        try branches.append(arena, .{
            .name = name,
            .base_branch = if (has_base) try creating.baseOf(app, name) else "",
            .issue = issue,
            .proposal = try db_mod.proposals.findActive(db, arena, name),
        });
    }
    return json.text(arena, .{ .branches = branches.items });
}

pub fn viewPolicy(app: *App) ![]const u8 {
    const text = try policy.read(app.arena, app.io);
    return json.text(app.arena, .{
        .body = text,
        .body_html = try markdown.render(app.arena, text, .{ .at = null, .db = &app.db }),
        .revision = @as([]const u8, &policy.revisionOf(text)),
    });
}

pub const PolicyBody = struct { body: []const u8, revision: []const u8 };

pub fn changePolicy(app: *App, body: PolicyBody) ![]const u8 {
    if (body.body.len > policy.max_size) {
        return app.db.refuse(error.InvalidRequest, "a policy can have {d} KiB at most", .{policy.max_size >> 10});
    }
    if (!try policy.write(app.arena, app.io, body.body, body.revision)) {
        return app.db.refuse(error.EditConflict, "the policy was changed after you opened it", .{});
    }
    return viewPolicy(app);
}

/// The learned patterns, newest first.
pub fn listPatterns(app: *App) ![]const u8 {
    const found = try patterns.parse(app.arena, try patterns.read(app.arena, app.io));
    const View = struct { id: []const u8, context: []const u8, pattern: []const u8, added_on: []const u8 };
    const views = try app.arena.alloc(View, found.len);
    for (found, 1..) |pattern, i| {
        views[found.len - i] = .{ .id = pattern.id, .context = pattern.context, .pattern = pattern.pattern, .added_on = pattern.ts };
    }
    return json.text(app.arena, .{ .patterns = views });
}
