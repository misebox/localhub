//! Publishing a proposal as a pull request on GitHub, from `lh pr publish` and the page.

const std = @import("std");
const App = @import("app.zig").App;
const db_mod = @import("db.zig");
const github = @import("github.zig");
const merging = @import("merging.zig");

const items = db_mod.items;
const proposals = db_mod.proposals;

/// Runs `gh pr create` and records the pull request; returns its URL. `seen` is the
/// commit the user saw; null skips the check. Outside a transaction: the database
/// is not locked while gh runs.
pub fn publish(app: *App, id: u32, seen: ?[]const u8) ![]const u8 {
    const db = &app.db;
    const item = try items.getLiveOf(db, app.arena, id, .proposal);
    const proposal = try proposals.get(db, app.arena, id);
    const branch = proposal.branch orelse return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    const commits = try app.commitsOf(id) orelse return db.refuse(error.InvalidState, "the branch {s} is gone", .{branch});
    try merging.checkSeen(app, branch, seen, commits.head);
    try proposals.checkPublishable(db, app.arena, id, commits.head);
    const result = github.create(app.arena, app.io, .{
        .base_branch = proposal.base_branch,
        .branch = branch,
        .title = item.title,
        .body = item.body,
    }) catch |err| switch (err) {
        error.FileNotFound => return db.refuse(error.PublishFailed, "gh is not installed: https://cli.github.com", .{}),
        else => return err,
    };
    const url = switch (result) {
        .url => |url| url,
        .failure => |text| return db.refuse(error.PublishFailed, "{s}", .{text}),
    };
    try app.begin();
    try proposals.recordPublish(db, id, url, app.by);
    try app.commit();
    return url;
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
