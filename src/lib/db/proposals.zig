//! Proposals: their state, issues, verdicts and merge.

const std = @import("std");
const db_mod = @import("../db.zig");
const issues = @import("issues.zig");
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
    /// The pull request it was published as.
    published_url: ?[]const u8,
};

pub const Summary = struct {
    id: u32,
    title: []const u8,
    state: items.State,
    mark: ?items.Mark,
    branch: ?[]const u8,
    base_branch: []const u8,
    head_commit: ?[]const u8,
    published_url: ?[]const u8,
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
        "INSERT INTO proposals (item_id, state, is_draft, branch, base_branch) VALUES (?, 'open', ?, ?, ?)",
        .{ id, new.is_draft, new.branch, new.base_branch },
    );
    for (new.issues) |issue| try addIssue(db, arena, id, issue);
    return id;
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Proposal {
    const found = try db.first(arena, Proposal, "SELECT branch, base_branch, base_commit, head_commit, merge_commit, published_url FROM proposals WHERE item_id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no proposal #{d}", .{id});
}

/// All proposals that are not deleted, newest first.
pub fn list(db: *Db, arena: Allocator) ![]Summary {
    return db.all(arena, Summary, "SELECT i.id, i.title, p.state, " ++ items.select_proposal_mark ++ ",\n" ++
        \\  p.branch, p.base_branch, p.head_commit, p.published_url,
        \\  (SELECT count(*) FROM comments c WHERE c.item_id = i.id AND c.is_deleted = 0),
        \\  (SELECT count(*) FROM comments c WHERE c.item_id = i.id AND c.is_deleted = 0 AND c.is_resolved = 0 AND c.parent_id IS NULL),
        \\  i.created_at, i.updated_at
        \\FROM items i JOIN proposals p ON p.item_id = i.id
        \\WHERE i.is_deleted = 0 ORDER BY i.id DESC
    , .{});
}

/// Links to proposals `i` `p`.
pub const select_refs = "SELECT i.id, i.title, p.state, " ++ items.select_proposal_mark ++ "\n";

/// The open proposal of a branch.
pub fn findOpen(db: *Db, arena: Allocator, branch: []const u8) !?u32 {
    const Row = struct { id: u32 };
    const row = try db.first(arena, Row, "SELECT item_id FROM proposals WHERE branch = ? AND state = 'open'", .{branch});
    return if (row) |found| found.id else null;
}

pub const OfBranch = struct { id: u32, title: []const u8, state: items.State, mark: ?items.Mark, head_commit: ?[]const u8 };

/// The proposals that a branch has had, newest first.
pub fn listOfBranch(db: *Db, arena: Allocator, branch: []const u8) ![]OfBranch {
    return db.all(arena, OfBranch, "SELECT i.id, i.title, p.state, " ++ items.select_proposal_mark ++ ", p.head_commit\n" ++
        \\FROM proposals p JOIN items i ON i.id = p.item_id
        \\WHERE p.branch = ? AND i.is_deleted = 0 ORDER BY i.id DESC
    , .{branch});
}

/// The proposal that a review of an older lh became.
pub fn findByReview(db: *Db, arena: Allocator, review: u32) !?u32 {
    const row = try db.first(arena, struct { id: u32 }, "SELECT proposal_id FROM legacy_reviews WHERE review_id = ?", .{review});
    return if (row) |found| found.id else null;
}

fn checkBranchIsFree(db: *Db, arena: Allocator, branch: []const u8, own_id: ?u32) !void {
    const other = try findOpen(db, arena, branch) orelse return;
    if (other != own_id) return db.refuse(error.BranchHasProposal, "{s} already has #{d}", .{ branch, other });
}

/// Open proposals that merge into `branch`.
pub fn listInto(db: *Db, arena: Allocator, branch: []const u8) ![]items.Ref {
    return db.all(arena, items.Ref, select_refs ++
        \\FROM proposals p JOIN items i ON i.id = p.item_id
        \\WHERE p.base_branch = ? AND p.state = 'open' ORDER BY i.id
    , .{branch});
}

// ---- State ----

/// Marks an open proposal as a draft, or takes the mark off.
pub fn setDraft(db: *Db, arena: Allocator, id: u32, is_draft: bool, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .open) return items.refuseState(db, item, "only an open proposal can be a draft or ready");
    if ((item.mark == .draft) == is_draft) return items.refuseState(db, item, "nothing to change");
    if (item.mark == .published) return items.refuseState(db, item, "it cannot be a draft");
    if (!is_draft and (try get(db, arena, id)).branch == null) return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    try db.run("UPDATE proposals SET is_draft = ? WHERE item_id = ?", .{ is_draft, id });
    try items.addEvent(db, id, .{ .kind = if (is_draft) .drafted else .readied }, by);
    try items.touch(db, id, by);
}

pub fn setBranch(db: *Db, arena: Allocator, id: u32, branch: []const u8, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .open) return items.refuseState(db, item, "only an open proposal can get another branch");
    if (std.mem.eql(u8, (try get(db, arena, id)).branch orelse "", branch)) return items.refuseState(db, item, "nothing to change");
    try checkBranchIsFree(db, arena, branch, id);
    try db.run("UPDATE proposals SET branch = ? WHERE item_id = ?", .{ branch, id });
    try items.touch(db, id, by);
}

/// Makes an open proposal merge into `base`. The verdicts before no longer count,
/// as the result of the merge changes.
pub fn setBase(db: *Db, arena: Allocator, id: u32, base: []const u8, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .open) return items.refuseState(db, item, "only an open proposal can get another base branch");
    const proposal = try get(db, arena, id);
    if (std.mem.eql(u8, proposal.base_branch, base)) return items.refuseState(db, item, "nothing to change");
    if (std.mem.eql(u8, proposal.branch orelse "", base)) return db.refuse(error.InvalidRequest, "{s} is the branch of #{d}", .{ base, id });
    try db.run("UPDATE proposals SET base_branch = ? WHERE item_id = ?", .{ base, id });
    const detail = try std.fmt.allocPrint(arena, "{s} {s}", .{ proposal.base_branch, base });
    try items.addEvent(db, id, .{ .kind = .base_changed, .detail = detail }, by);
    try items.touch(db, id, by);
}

/// Opens a closed proposal that was not merged; a draft again if it was one.
pub fn reopen(db: *Db, arena: Allocator, id: u32, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (item.state != .closed or item.mark == .merged) {
        return items.refuseState(db, item, "only a closed proposal that was not merged can be reopened");
    }
    const Row = struct { before: ?[]const u8 };
    const closed = try db.first(arena, Row, "SELECT detail FROM events WHERE item_id = ? AND kind = 'closed' ORDER BY id DESC LIMIT 1", .{id});
    const was_draft = if (closed) |row| std.mem.eql(u8, row.before orelse "", "draft") else false;
    if ((try get(db, arena, id)).branch) |branch| {
        try checkBranchIsFree(db, arena, branch, id);
    } else if (!was_draft) {
        return db.refuse(error.InvalidState, "#{d} has no branch", .{id});
    }
    try db.run(
        "UPDATE proposals SET state = 'open', is_draft = ?, finished_at = NULL, base_commit = NULL, head_commit = NULL WHERE item_id = ?",
        .{ was_draft, id },
    );
    try items.addEvent(db, id, .{ .kind = .reopened }, by);
    try items.touch(db, id, by);
}

// ---- Issues ----

pub fn listIssues(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return issues.listRefs(db, arena,
        \\FROM proposal_issues l
        \\JOIN items i ON i.id = l.issue_id JOIN issues s ON s.item_id = i.id
        \\WHERE l.proposal_id = ? AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

pub fn link(db: *Db, arena: Allocator, id: u32, issue: u32, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .proposal);
    try addIssue(db, arena, id, issue);
    try items.touch(db, id, by);
}

/// Returns whether they were linked.
pub fn unlink(db: *Db, arena: Allocator, id: u32, issue: u32, by: By) !bool {
    _ = try items.getLiveOf(db, arena, id, .proposal);
    const Row = struct { id: u32 };
    const removed = try db.first(
        arena,
        Row,
        "DELETE FROM proposal_issues WHERE proposal_id = ? AND issue_id = ? RETURNING issue_id",
        .{ id, issue },
    );
    if (removed == null) return false;
    try items.touch(db, id, by);
    return true;
}

fn addIssue(db: *Db, arena: Allocator, id: u32, issue: u32) !void {
    _ = try items.getLiveOf(db, arena, issue, .issue);
    try db.run("INSERT OR IGNORE INTO proposal_issues (proposal_id, issue_id) VALUES (?, ?)", .{ id, issue });
}

// ---- Verdict and merge ----

/// The last verdict, or null if it was withdrawn, for a commit other than `head`,
/// or given before the base branch changed.
pub fn verdictAt(db: *Db, arena: Allocator, id: u32, head: []const u8) !?Verdict {
    const Row = struct { kind: items.EventKind, commit: ?[]const u8 };
    const last = try db.first(arena, Row,
        \\SELECT kind, commit_hash FROM events
        \\WHERE item_id = ? AND kind IN ('approved', 'changes_requested', 'verdict_withdrawn', 'base_changed') ORDER BY id DESC LIMIT 1
    , .{id}) orelse return null;
    if (!std.mem.eql(u8, last.commit orelse "", head)) return null;
    return switch (last.kind) {
        .approved => .approved,
        .changes_requested => .changes_requested,
        else => null,
    };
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
    if (!isReady(item)) return items.refuseState(db, item, "only an open proposal that is not a draft gets a verdict");
    if (judgement.verdict == .approved and judgement.requires_resolved) try checkResolved(db, arena, id);
    const kind: items.EventKind = switch (judgement.verdict) {
        .approved => .approved,
        .changes_requested => .changes_requested,
    };
    try items.addEvent(db, id, .{ .kind = kind, .commit = judgement.head }, by);
    try items.touch(db, id, by);
}

/// Takes back the verdict on `head`, the newest commit of the branch.
pub fn withdrawVerdict(db: *Db, arena: Allocator, id: u32, head: []const u8, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    if (!isReady(item)) return items.refuseState(db, item, "only an open proposal that is not a draft has a verdict to withdraw");
    if (try verdictAt(db, arena, id, head) == null) {
        return db.refuse(error.InvalidState, "#{d} has no verdict on its newest commit", .{id});
    }
    try items.addEvent(db, id, .{ .kind = .verdict_withdrawn, .commit = head }, by);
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

pub fn checkResolved(db: *Db, arena: Allocator, id: u32) !void {
    const unresolved = try listUnresolved(db, arena, id);
    if (unresolved.len == 0) return;
    var list_text: std.ArrayList(u8) = .empty;
    for (unresolved) |number| try list_text.print(arena, " #{d}.{d}", .{ id, number });
    return db.refuse(error.UnresolvedComments, "unresolved comments:{s}", .{list_text.items});
}

/// Open and not a draft: it can get a verdict and be merged.
pub fn isReady(item: items.Item) bool {
    return item.state == .open and item.mark != .draft;
}

pub fn checkApproved(db: *Db, arena: Allocator, id: u32, head: []const u8) !void {
    if (try verdictAt(db, arena, id, head) != .approved) {
        return db.refuse(error.NotApproved, "#{d} is not approved at its newest commit", .{id});
    }
}

/// Refuses unless the proposal can be published at `head`, its newest commit: open
/// and not published yet. A pull request that is not a draft also needs a proposal
/// that is not a draft, approved at `head`.
pub fn checkPublishable(db: *Db, arena: Allocator, id: u32, head: []const u8, is_draft: bool) !void {
    const item = try items.getLiveOf(db, arena, id, .proposal);
    // A draft proposal keeps its draft mark when it is published.
    if ((try get(db, arena, id)).published_url) |url| return db.refuse(error.InvalidState, "#{d} is published already as {s}", .{ id, url });
    if (item.state != .open) return items.refuseState(db, item, "only an open proposal can be published");
    if (is_draft) return;
    if (item.mark == .draft) return items.refuseState(db, item, "it can be published only as a draft pull request");
    if (try verdictAt(db, arena, id, head) != .approved) {
        return db.refuse(error.NotApproved, "#{d} is not approved at its newest commit; it can be published only as a draft pull request", .{id});
    }
}

/// Records the pull request that a proposal was published as, and its base branch
/// on GitHub. The event's detail is "<url> <base>"; older ones have only the URL.
pub fn recordPublish(db: *Db, arena: Allocator, id: u32, url: []const u8, base: []const u8, by: By) !void {
    const detail = try std.fmt.allocPrint(arena, "{s} {s}", .{ url, base });
    try db.run("UPDATE proposals SET published_url = ? WHERE item_id = ?", .{ url, id });
    try items.addEvent(db, id, .{ .kind = .published, .detail = detail }, by);
    try items.touch(db, id, by);
}

/// Refuses a merge here of a published proposal: it is merged on GitHub.
pub fn checkNotPublished(db: *Db, arena: Allocator, id: u32) !void {
    const url = (try get(db, arena, id)).published_url orelse return;
    return db.refuse(error.InvalidState, "#{d} is published as {s}; merge it on GitHub", .{ id, url });
}

/// Records a merge that git has done, here or on GitHub. `commits` is null when the
/// branch is not here.
pub fn recordMerge(db: *Db, id: u32, commits: ?items.Commits, merge_commit: []const u8, by: By) !void {
    const base = if (commits) |found| found.base else null;
    const head = if (commits) |found| found.head else null;
    try db.run(
        "UPDATE proposals SET state = 'closed', finished_at = ?, base_commit = ?, head_commit = ?, merge_commit = ? WHERE item_id = ?",
        .{ by.at, base, head, merge_commit, id },
    );
    try items.addEvent(db, id, .{ .kind = .merged, .commit = head }, by);
    try items.touch(db, id, by);
}

pub const Published = struct { id: u32, url: []const u8 };

/// The open proposals that were published, oldest first.
pub fn listPublishedOpen(db: *Db, arena: Allocator) ![]Published {
    return db.all(arena, Published,
        \\SELECT p.item_id, p.published_url FROM proposals p JOIN items i ON i.id = p.item_id
        \\WHERE p.state = 'open' AND p.published_url IS NOT NULL AND i.is_deleted = 0 ORDER BY p.item_id
    , .{});
}

/// Closes the issues of a merged proposal that no open proposal other than a
/// draft needs. Returns their ids.
pub fn closeFinishedIssues(db: *Db, arena: Allocator, id: u32, by: By) ![]u32 {
    const Row = struct { id: u32 };
    const rows = try db.all(arena, Row,
        \\SELECT s.item_id FROM proposal_issues l
        \\JOIN issues s ON s.item_id = l.issue_id JOIN items i ON i.id = s.item_id
        \\WHERE l.proposal_id = ? AND s.state = 'open' AND i.is_deleted = 0 AND NOT EXISTS (
        \\  SELECT 1 FROM proposal_issues o JOIN proposals p ON p.item_id = o.proposal_id
        \\  WHERE o.issue_id = l.issue_id AND p.state = 'open' AND p.is_draft = 0
        \\) ORDER BY s.item_id
    , .{id});
    const closed = try arena.alloc(u32, rows.len);
    for (rows, closed) |row, *issue| {
        try items.close(db, arena, row.id, null, by);
        issue.* = row.id;
    }
    return closed;
}
