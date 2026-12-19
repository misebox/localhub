//! What `lh issue show` and `lh pr show` tell first: the waiting request, and what changed since the
//! agent last looked.

const std = @import("std");
const Io = std.Io;
const App = @import("app.zig").App;
const branches = @import("branches.zig");
const date = @import("date.zig");
const db_mod = @import("db.zig");
const files = @import("files.zig");
const git = @import("git.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const items = db_mod.items;
const visits = db_mod.visits;

const before_path = paths.localhub_dir ++ "/tmp/text-before";
const after_path = paths.localhub_dir ++ "/tmp/text-after";

pub const Visit = struct {
    request: ?items.Request,
    /// Null for a person, and for an agent that has not been here before.
    changes: ?Changes,
};

pub const Changes = struct {
    since: []const u8,
    /// The title before, if it was edited.
    old_title: ?[]const u8,
    /// The hunks of a unified diff, if the body was edited.
    body_diff: ?[]const u8,
    /// Numbers of the comments.
    new_comments: []const u32,
    edited_comments: []const u32,
    events: []const items.Event,
    commits: []const Commit,

    pub fn isEmpty(changes: Changes) bool {
        return changes.old_title == null and changes.body_diff == null and changes.new_comments.len == 0 and
            changes.edited_comments.len == 0 and changes.events.len == 0 and changes.commits.len == 0;
    }
};

pub const Commit = struct { hash: []const u8, subject: []const u8 };

/// Called once by `lh issue show` and `lh pr show`. For an agent, the request counts as seen after it.
pub fn start(app: *App, id: u32) !Visit {
    const db = &app.db;
    if (app.by.author.kind == .human) return .{ .request = try items.findRequest(db, app.arena, id), .changes = null };
    try app.begin();
    const item = try items.get(db, app.arena, id);
    const visit: Visit = .{
        .request = try items.findRequest(db, app.arena, id),
        .changes = if (try visits.changesFor(db, app.arena, id, app.by)) |changes| try describe(app, item, changes) else null,
    };
    try visits.record(db, app.arena, id, app.by);
    try app.commit();
    return visit;
}

fn describe(app: *App, item: items.Item, changes: visits.Changes) !Changes {
    const old = changes.old_text orelse visits.Text{ .title = item.title, .body = item.body };
    return .{
        .since = changes.since,
        .old_title = if (std.mem.eql(u8, old.title, item.title)) null else old.title,
        .body_diff = if (std.mem.eql(u8, old.body, item.body)) null else try diffTexts(app.arena, app.io, old.body, item.body),
        .new_comments = changes.new_comments,
        .edited_comments = changes.edited_comments,
        .events = changes.events,
        .commits = if (item.kind == .proposal) try commitsSince(app, item.id, changes.since) else &.{},
    };
}

fn commitsSince(app: *App, id: u32, since: []const u8) ![]const Commit {
    var list: std.ArrayList(Commit) = .empty;
    const range = try app.commitsOf(id) orelse return list.items;
    const start_time = date.parseUtc(since) orelse return error.UnexpectedValue;
    for (try branches.listCommits(app.arena, app.io, id, range.base, range.head)) |commit| {
        if (commit.is_replaced or commit.info.time < start_time) continue;
        try list.append(app.arena, .{ .hash = commit.info.hash, .subject = commit.info.subject });
    }
    return list.items;
}

/// The hunks of the diff. The lh lock must be held, for the two files.
fn diffTexts(arena: Allocator, io: Io, before: []const u8, after: []const u8) ![]const u8 {
    defer for ([_][]const u8{ before_path, after_path }) |path| Io.Dir.cwd().deleteFile(io, path) catch {};
    try files.writeAtomic(io, before_path, try withLineEnd(arena, before));
    try files.writeAtomic(io, after_path, try withLineEnd(arena, after));
    const result = try git.runIn(arena, io, ".", &.{
        "diff", "--no-index", "--no-ext-diff", "--no-textconv", "--no-color", "--text", "--", before_path, after_path,
    });
    if (result.exit_code > 1) return error.GitCommandFailed;
    const hunks = std.mem.find(u8, result.stdout, "@@ ") orelse return "";
    return std.mem.trimEnd(u8, result.stdout[hunks..], "\n");
}

fn withLineEnd(arena: Allocator, text: []const u8) ![]const u8 {
    return if (std.mem.endsWith(u8, text, "\n")) text else std.mem.concat(arena, u8, &.{ text, "\n" });
}
