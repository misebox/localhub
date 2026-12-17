//! Proposals: their state, issues, verdicts and merge.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Verdict = enum { approved, changes_requested };

pub const Proposal = struct {
    branch: ?[]const u8,
    base_branch: []const u8,
    /// Set when it is finished; until then git knows them.
    base_commit: ?[]const u8,
    head_commit: ?[]const u8,
    merge_commit: ?[]const u8,
};

pub const Summary = struct {
    id: u32,
    title: []const u8,
    state: items.State,
    branch: ?[]const u8,
    base_branch: []const u8,
    head_commit: ?[]const u8,
    comment_count: u32,
    unresolved_count: u32,
    created_at: []const u8,
    updated_at: []const u8,
};

pub const New = struct {
    title: []const u8,
    body: []const u8 = "",
    branch: ?[]const u8,
    base_branch: []const u8,
    is_draft: bool = false,
    issues: []const u32 = &.{},
};

pub fn create(db: *Db, arena: Allocator, new: New, by: By) !u32 {
    if (new.branch) |branch| {
        try checkBranchIsFree(db, arena, branch, null);
    } else if (!new.is_draft) {
        return db.refuse(error.InvalidRequest, "a proposal without a branch must be a draft", .{});
    }
    const id = try items.insert(db, .proposal, new.title, new.body, by);
    try db.run(
        "INSERT INTO proposals (item_id, state, branch, base_branch) VALUES (?, ?, ?, ?)",
        .{ id, if (new.is_draft) items.State.draft else items.State.open, new.branch, new.base_branch },
    );
    for (new.issues) |issue| try addIssue(db, arena, id, issue);
    return id;
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Proposal {
    const found = try db.first(arena, Proposal, "SELECT branch, base_branch, base_commit, head_commit, merge_commit FROM proposals WHERE item_id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no proposal #{d}", .{id});
}

/// All proposals that are not deleted, newest first.
pub fn list(db: *Db, arena: Allocator) ![]Summary {
    return db.all(arena, Summary,
        \\SELECT i.id, i.title, p.state, p.branch, p.base_branch, p.head_commit,
        \\  (SELECT count(*) FROM comments c WHERE c.item_id = i.id AND c.is_deleted = 0),
        \\  (SELECT count(*) FROM comments c WHERE c.item_id = i.id AND c.is_deleted = 0 AND c.is_resolved = 0 AND c.parent_id IS NULL),
        \\  i.created_at, i.updated_at
        \\FROM items i JOIN proposals p ON p.item_id = i.id
        \\WHERE i.is_deleted = 0 ORDER BY i.id DESC
    , .{});
}

/// The draft or open proposal of a branch.
pub fn findActive(db: *Db, arena: Allocator, branch: []const u8) !?u32 {
    const Row = struct { id: u32 };
    const row = try db.first(arena, Row, "SELECT item_id FROM proposals WHERE branch = ? AND state IN ('draft', 'open')", .{branch});
    return if (row) |found| found.id else null;
}

pub const OfBranch = struct { id: u32, title: []const u8, state: items.State, head_commit: ?[]const u8 };

/// The proposals that a branch has had, newest first.
pub fn listOfBranch(db: *Db, arena: Allocator, branch: []const u8) ![]OfBranch {
    return db.all(arena, OfBranch,
        \\SELECT i.id, i.title, p.state, p.head_commit FROM proposals p JOIN items i ON i.id = p.item_id
        \\WHERE p.branch = ? AND i.is_deleted = 0 ORDER BY i.id DESC
    , .{branch});
}

/// The proposal that a review of an older lh became.
pub fn findByReview(db: *Db, arena: Allocator, review: u32) !?u32 {
    const row = try db.first(arena, struct { id: u32 }, "SELECT proposal_id FROM legacy_reviews WHERE review_id = ?", .{review});
    return if (row) |found| found.id else null;
}

fn checkBranchIsFree(db: *Db, arena: Allocator, branch: []const u8, own_id: ?u32) !void {
    const other = try findActive(db, arena, branch) orelse return;
    if (other != own_id) return db.refuse(error.BranchHasProposal, "{s} already has #{d}", .{ branch, other });
}

/// Draft and open proposals that merge into `branch`.
pub fn listInto(db: *Db, arena: Allocator, branch: []const u8) ![]items.Ref {
    return db.all(arena, items.Ref,
        \\SELECT i.id, i.title, p.state FROM proposals p JOIN items i ON i.id = p.item_id
        \\WHERE p.base_branch = ? AND p.state IN ('draft', 'open') ORDER BY i.id
    , .{branch});
}

// ---- State ----

pub const ActiveState = enum { draft, open };

/// Makes it a draft or open, also from closed.
pub fn setState(db: *Db, arena: Allocator, id: u32, state: ActiveState, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    const to: items.State = if (state == .draft) .draft else .open;
    if (item.state == to or item.state == .merged) return items.refuseState(db, item, to);
    const proposal = try get(db, arena, id);
    if (proposal.branch) |branch| {
        try checkBranchIsFree(db, arena, branch, id);
    } else if (state == .open) {
        return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    }
    try db.run(
        "UPDATE proposals SET state = ?, finished_at = NULL, base_commit = NULL, head_commit = NULL WHERE item_id = ?",
        .{ to, id },
    );
    const kind: items.EventKind = if (item.state == .closed) .reopened else if (state == .open) .readied else .drafted;
    try items.addEvent(db, id, .{ .kind = kind }, by);
    try items.touch(db, id, by);
}

/// Opens a closed proposal in the state it had before.
pub fn reopen(db: *Db, arena: Allocator, id: u32, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .closed) return items.refuseState(db, item, .open);
    const Row = struct { before: ?items.State };
    const closed = try db.first(arena, Row, "SELECT detail FROM events WHERE item_id = ? AND kind = 'closed' ORDER BY id DESC LIMIT 1", .{id});
    const was_draft = if (closed) |row| row.before == .draft else false;
    try setState(db, arena, id, if (was_draft) .draft else .open, by);
}

// ---- Issues ----

pub fn listIssues(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return db.all(arena, items.Ref,
        \\SELECT i.id, i.title, s.status FROM proposal_issues l
        \\JOIN items i ON i.id = l.issue_id JOIN issues s ON s.item_id = i.id
        \\WHERE l.proposal_id = ? AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

pub fn link(db: *Db, arena: Allocator, id: u32, issue: u32, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .proposal);
    try addIssue(db, arena, id, issue);
    try items.touch(db, id, by);
}

pub fn unlink(db: *Db, arena: Allocator, id: u32, issue: u32, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .proposal);
    try db.run("DELETE FROM proposal_issues WHERE proposal_id = ? AND issue_id = ?", .{ id, issue });
    try items.touch(db, id, by);
}

fn addIssue(db: *Db, arena: Allocator, id: u32, issue: u32) !void {
    _ = try items.getLiveOf(db, arena, issue, .issue);
    try db.run("INSERT OR IGNORE INTO proposal_issues (proposal_id, issue_id) VALUES (?, ?)", .{ id, issue });
}

// ---- Verdict and merge ----

/// The last verdict, or null if it was for a commit other than `head`.
pub fn verdictAt(db: *Db, arena: Allocator, id: u32, head: []const u8) !?Verdict {
    const Row = struct { verdict: Verdict, commit: []const u8 };
    const last = try db.first(arena, Row,
        \\SELECT kind, commit_hash FROM events
        \\WHERE item_id = ? AND kind IN ('approved', 'changes_requested') ORDER BY id DESC LIMIT 1
    , .{id}) orelse return null;
    return if (std.mem.eql(u8, last.commit, head)) last.verdict else null;
}

pub const Judgement = struct {
    verdict: Verdict,
    /// The newest commit of the branch.
    head: []const u8,
    /// The `require_resolved` setting.
    requires_resolved: bool,
};

pub fn judge(db: *Db, arena: Allocator, id: u32, judgement: Judgement, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .open) {
        return db.refuse(error.InvalidState, "#{d} is {t}; only an open proposal gets a verdict", .{ id, item.state });
    }
    if (judgement.verdict == .approved and judgement.requires_resolved) try checkResolved(db, arena, id);
    const kind: items.EventKind = switch (judgement.verdict) {
        .approved => .approved,
        .changes_requested => .changes_requested,
    };
    try items.addEvent(db, id, .{ .kind = kind, .commit = judgement.head }, by);
    try items.touch(db, id, by);
}

/// The numbers of the unresolved threads.
pub fn listUnresolved(db: *Db, arena: Allocator, id: u32) ![]u32 {
    const Row = struct { number: u32 };
    const rows = try db.all(arena, Row,
        \\SELECT number FROM comments
        \\WHERE item_id = ? AND parent_id IS NULL AND is_resolved = 0 AND is_deleted = 0 ORDER BY number
    , .{id});
    const numbers = try arena.alloc(u32, rows.len);
    for (rows, numbers) |row, *number| number.* = row.number;
    return numbers;
}

fn checkResolved(db: *Db, arena: Allocator, id: u32) !void {
    const unresolved = try listUnresolved(db, arena, id);
    if (unresolved.len == 0) return;
    var list_text: std.ArrayList(u8) = .empty;
    for (unresolved) |number| try list_text.print(arena, " #{d}.{d}", .{ id, number });
    return db.refuse(error.UnresolvedComments, "unresolved comments:{s}", .{list_text.items});
}

pub const MergeCheck = struct { head: []const u8, requires_resolved: bool };

/// Refuses a merge that the state, the verdict or the comments do not allow.
pub fn checkMergeable(db: *Db, arena: Allocator, id: u32, check: MergeCheck) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .open) return items.refuseState(db, item, .merged);
    if (try verdictAt(db, arena, id, check.head) != .approved) {
        return db.refuse(error.NotApproved, "#{d} is not approved at its newest commit", .{id});
    }
    if (check.requires_resolved) try checkResolved(db, arena, id);
}

/// Records a merge that git has done.
pub fn recordMerge(db: *Db, id: u32, commits: items.Commits, merge_commit: []const u8, by: By) !void {
    try db.run(
        "UPDATE proposals SET state = 'merged', finished_at = ?, base_commit = ?, head_commit = ?, merge_commit = ? WHERE item_id = ?",
        .{ by.at, commits.base, commits.head, merge_commit, id },
    );
    try items.addEvent(db, id, .{ .kind = .merged, .commit = commits.head }, by);
    try items.touch(db, id, by);
}

/// Closes the issues of a merged proposal that no open proposal needs. Returns their ids.
pub fn closeFinishedIssues(db: *Db, arena: Allocator, id: u32, by: By) ![]u32 {
    const Row = struct { id: u32 };
    const rows = try db.all(arena, Row,
        \\SELECT s.item_id FROM proposal_issues l
        \\JOIN issues s ON s.item_id = l.issue_id JOIN items i ON i.id = s.item_id
        \\WHERE l.proposal_id = ? AND s.status <> 'closed' AND i.is_deleted = 0 AND NOT EXISTS (
        \\  SELECT 1 FROM proposal_issues o JOIN proposals p ON p.item_id = o.proposal_id
        \\  WHERE o.issue_id = l.issue_id AND p.state = 'open'
        \\) ORDER BY s.item_id
    , .{id});
    const closed = try arena.alloc(u32, rows.len);
    for (rows, closed) |row, *issue| {
        try items.close(db, arena, row.id, null, by);
        issue.* = row.id;
    }
    return closed;
}
