//! Rows with a given number and state, for data that was made by an older lh.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");
const issues = @import("issues.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;

/// `by` is the author and when the item was made.
fn addItem(db: *Db, id: u32, kind: items.Kind, title: []const u8, body: []const u8, by: By) !void {
    try db.run(
        \\INSERT INTO items (id, kind, title, body, author_kind, author, created_at, updated_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?7, ?7)
    , .{ id, kind, title, body, by.author.kind, by.author.name, by.at });
}

pub const Issue = struct {
    title: []const u8,
    body: []const u8,
    status: items.State,
    blocked_reason: ?[]const u8,
    slug: []const u8,
    closed_at: ?[]const u8,
};

pub fn addIssue(db: *Db, id: u32, issue: Issue, by: By) !void {
    try addItem(db, id, .issue, issue.title, issue.body, by);
    try db.run(
        "INSERT INTO issues (item_id, status, blocked_reason, slug, closed_at) VALUES (?, ?, ?, ?, ?)",
        .{ id, issue.status, issue.blocked_reason, issue.slug, issue.closed_at },
    );
}

/// A branch that another issue has already stays with that one.
pub fn addBranch(db: *Db, id: u32, branch: issues.Branch, at: []const u8) !void {
    try db.run(
        "INSERT OR IGNORE INTO issue_branches (issue_id, branch, base_branch, created_at) VALUES (?, ?, ?, ?)",
        .{ id, branch.name, branch.base, at },
    );
}

pub const Proposal = struct {
    title: []const u8,
    body: []const u8,
    state: items.State,
    branch: ?[]const u8,
    base_branch: []const u8,
    /// Null while it is open, and when git does not have them.
    commits: ?items.Commits,
    merge_commit: ?[]const u8,
    finished_at: ?[]const u8,
    issues: []const u32,
    /// Numbers of the reviews it is made from.
    reviews: []const u32,
};

pub fn addProposal(db: *Db, id: u32, proposal: Proposal, by: By) !void {
    try addItem(db, id, .proposal, proposal.title, proposal.body, by);
    const commits = proposal.commits;
    try db.run(
        \\INSERT INTO proposals (item_id, state, branch, base_branch, base_commit, head_commit, merge_commit, finished_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    , .{
        id,
        proposal.state,
        proposal.branch,
        proposal.base_branch,
        if (commits) |c| c.base else null,
        if (commits) |c| c.head else null,
        proposal.merge_commit,
        proposal.finished_at,
    });
    for (proposal.issues) |issue| {
        try db.run("INSERT INTO proposal_issues (proposal_id, issue_id) VALUES (?, ?)", .{ id, issue });
    }
    for (proposal.reviews) |review| {
        try db.run("INSERT INTO legacy_reviews (review_id, proposal_id) VALUES (?, ?)", .{ review, id });
    }
}

/// Makes "last updated" the time of the newest comment or event.
pub fn setUpdatedTimes(db: *Db) !void {
    try db.run(
        \\UPDATE items SET updated_at = max(created_at,
        \\  coalesce((SELECT max(c.created_at) FROM comments c WHERE c.item_id = items.id), ''),
        \\  coalesce((SELECT max(e.created_at) FROM events e WHERE e.item_id = items.id), ''))
    , .{});
}

/// Keeps the numbers up to `last` from being given to new items.
pub fn reserveNumbers(db: *Db, arena: Allocator, last: u32) !void {
    if (last == 0 or try items.find(db, arena, last) != null) return;
    const at = "1970-01-01T00:00:00Z";
    try addItem(db, last, .issue, "reserved", "", .{ .author = .{ .kind = .human, .name = "" }, .at = at });
    try db.run("DELETE FROM items WHERE id = ?", .{last});
}

pub const Counts = struct { issues: u32, proposals: u32, reviews: u32, comments: u32, attachments: u32 };

pub fn count(db: *Db, arena: Allocator) !Counts {
    const counts = try db.first(arena, Counts,
        \\SELECT (SELECT count(*) FROM issues), (SELECT count(*) FROM proposals),
        \\  (SELECT count(*) FROM legacy_reviews), (SELECT count(*) FROM comments), (SELECT count(*) FROM attachments)
    , .{});
    return counts orelse error.UnexpectedValue;
}

/// Whether `db` has every item of `other`, made at the same time.
pub fn hasItemsOf(db: *Db, other: *Db, arena: Allocator) !bool {
    const Item = struct { id: u32, kind: items.Kind, title: []const u8, created_at: []const u8 };
    const Found = struct { id: u32 };
    for (try other.all(arena, Item, "SELECT id, kind, title, created_at FROM items", .{})) |item| {
        const found = try db.first(
            arena,
            Found,
            "SELECT id FROM items WHERE id = ? AND kind = ? AND title = ? AND created_at = ?",
            .{ item.id, item.kind, item.title, item.created_at },
        );
        if (found == null) return false;
    }
    return true;
}

pub fn isIntact(db: *Db, arena: Allocator) !bool {
    const Result = struct { text: []const u8 };
    const result = try db.first(arena, Result, "PRAGMA integrity_check", .{});
    return if (result) |row| std.mem.eql(u8, row.text, "ok") else false;
}
