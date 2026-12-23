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
