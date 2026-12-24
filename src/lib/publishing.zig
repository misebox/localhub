//! Publishing a proposal as a pull request on GitHub, from `lh pr publish` and the page.

const std = @import("std");
const App = @import("app.zig").App;
const db_mod = @import("db.zig");
const git = @import("git.zig");
const github = @import("github.zig");
const merging = @import("merging.zig");

const items = db_mod.items;
const proposals = db_mod.proposals;

pub const Options = struct {
    /// A branch of the remote for the pull request to merge into; null: the
    /// proposal's base branch.
    base: ?[]const u8 = null,
    /// A draft pull request, which needs no approval.
    is_draft: bool = false,
};

/// Runs `gh pr create` and records the pull request; returns its URL. `seen` is the
/// commit the user saw; null skips the check. Outside a transaction: the database
/// is not locked while gh runs.
pub fn publish(app: *App, id: u32, seen: ?[]const u8, options: Options) ![]const u8 {
    const db = &app.db;
    const item = try items.getLiveOf(db, app.arena, id, .proposal);
    const proposal = try proposals.get(db, app.arena, id);
    const branch = proposal.branch orelse return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    const commits = try app.commitsOf(id) orelse return db.refuse(error.InvalidState, "the branch {s} is gone", .{branch});
    try merging.checkSeen(app, branch, seen, commits.head);
    try proposals.checkPublishable(db, app.arena, id, commits.head, options.is_draft);
    const base = options.base orelse proposal.base_branch;
    if (options.base != null) try checkRemoteBranch(app, branch, base);
    const result = github.create(app.arena, app.io, .{
        .base_branch = base,
        .branch = branch,
        .title = item.title,
        .body = item.body,
        .is_draft = options.is_draft,
    }) catch |err| switch (err) {
        error.FileNotFound => return db.refuse(error.PublishFailed, "gh is not installed: https://cli.github.com", .{}),
        else => return err,
    };
    const url = switch (result) {
        .url => |url| url,
        .failure => |text| return db.refuse(error.PublishFailed, "{s}", .{text}),
    };
    try app.begin();
    try proposals.recordPublish(db, app.arena, id, url, base, app.by);
    try app.commit();
    return url;
}

/// A remote of the repository and its branches, without the "<name>/" prefix and
/// HEAD, by name.
pub const Remote = struct { name: []const u8, branches: []const []const u8 };

/// The remote that a pull request of `branch` goes to: that of its upstream, else
/// origin, else the only one. Null if there is none to choose.
pub fn findRemote(app: *App, branch: ?[]const u8) !?Remote {
    const arena = app.arena;
    var names: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, try git.runOrFail(arena, app.io, &.{"remote"}), '\n');
    while (lines.next()) |line| try names.append(arena, line);
    const upstream: ?[]const u8 = if (branch) |name| upstream: {
        const key = try std.fmt.allocPrint(arena, "branch.{s}.remote", .{name});
        const result = try git.run(arena, app.io, &.{ "config", "--get", key });
        break :upstream if (result.success()) std.mem.trim(u8, result.stdout, " \r\n") else null;
    } else null;
    const name = for ([_]?[]const u8{ upstream, "origin" }) |candidate| {
        if (candidate) |found| if (contains(names.items, found)) break found;
    } else if (names.items.len == 1) names.items[0] else return null;

    const prefix = try std.fmt.allocPrint(arena, "refs/remotes/{s}/", .{name});
    const refs = try git.runOrFail(arena, app.io, &.{ "for-each-ref", "--format=%(refname)", prefix[0 .. prefix.len - 1] });
    var branches: std.ArrayList([]const u8) = .empty;
    lines = std.mem.tokenizeScalar(u8, refs, '\n');
    while (lines.next()) |ref| {
        const short = ref[prefix.len..];
        if (!std.mem.eql(u8, short, "HEAD")) try branches.append(arena, short);
    }
    return .{ .name = name, .branches = branches.items };
}

fn checkRemoteBranch(app: *App, branch: []const u8, base: []const u8) !void {
    const remote = try findRemote(app, branch) orelse return app.db.refuse(error.InvalidRequest, "there is no git remote with a branch {s}", .{base});
    if (!contains(remote.branches, base)) return app.db.refuse(error.InvalidRequest, "{s} is not a branch of the remote {s}", .{ base, remote.name });
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |found| {
        if (std.mem.eql(u8, found, name)) return true;
    }
    return false;
}

pub const Synced = union(enum) {
    merged: struct { commit: []const u8, closed_issues: []const u32 },
    closed,
    open,
    /// What gh printed on stderr, or why its answer was not used.
    failure: []const u8,
};

/// Records what became of a published proposal on GitHub: a merge closes it and
/// its issues that nothing else needs, as `lh pr merge` does, without git; the
/// merge commit need not be here. The branch is kept. Outside a transaction, as
/// `publish`. error.FileNotFound: gh is not installed.
pub fn sync(app: *App, published: proposals.Published) !Synced {
    const id = published.id;
    const pull = switch (try github.view(app.arena, app.io, published.url)) {
        .pull => |pull| pull,
        .failure => |text| return .{ .failure = text },
    };
    if (pull.state == .OPEN) return .open;
    const commits = try app.commitsOf(id);
    if (pull.state == .CLOSED) {
        try app.begin();
        try items.close(&app.db, app.arena, id, commits, app.by);
        try app.commit();
        return .closed;
    }
    const commit = pull.merge_commit orelse return .{ .failure = "gh pr view gave no merge commit" };
    try app.begin();
    try proposals.recordMerge(&app.db, id, commits, commit, app.by);
    const closed_issues = try proposals.closeFinishedIssues(&app.db, app.arena, id, app.by);
    try app.commit();
    return .{ .merged = .{ .commit = commit, .closed_issues = closed_issues } };
}
