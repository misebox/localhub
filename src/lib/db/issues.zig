//! Issues: their state, branches, dependencies and parents.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");
const proposals = @import("proposals.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Branch = struct { name: []const u8, base: []const u8 };
pub const Issue = struct { blocked_reason: ?[]const u8, slug: []const u8, issue_type: ?IssueType, parent_id: ?u32 };

/// The kind of work an issue is.
pub const IssueType = enum {
    bug,
    feature,
    /// No change of behavior. Making it faster is a feature.
    refactor,
    /// Writing down what was decided.
    docs,
    /// Deciding how to do something.
    design,
    @"test",
    /// Dependencies, CI, build scripts, the environment.
    chore,
    /// Gathering information. Finding the cause of a bug is a bug.
    research,
    /// Only how it looks changes, not what it does.
    appearance,

    pub const names = "bug, feature, refactor, docs, design, test, chore, research, appearance";

    /// Null for "", which means no type; error.InvalidRequest for an unknown name.
    pub fn parse(db: *Db, name: []const u8) !?IssueType {
        if (name.len == 0) return null;
        return std.meta.stringToEnum(IssueType, name) orelse
            db.refuse(error.InvalidRequest, "there is no issue type {s} (types: " ++ names ++ ")", .{name});
    }
};

pub const Summary = struct {
    id: u32,
    title: []const u8,
    state: items.State,
    blocked_reason: ?[]const u8,
    issue_type: ?IssueType,
    parent_id: ?u32,
    comment_count: u32,
    unresolved_count: u32,
    created_at: []const u8,
    updated_at: []const u8,
};

pub const New = struct {
    title: []const u8,
    body: []const u8 = "",
    /// The part of its branch names after the number.
    slug: []const u8,
    depends_on: []const u32 = &.{},
    issue_type: ?IssueType = null,
    parent: ?u32 = null,
};

pub fn create(db: *Db, arena: Allocator, new: New, by: By) !u32 {
    const id = try items.insert(db, .issue, new.title, new.body, by);
    try db.run("INSERT INTO issues (item_id, state, slug, issue_type) VALUES (?, 'open', ?, ?)", .{ id, new.slug, new.issue_type });
    try addDependencies(db, arena, id, new.depends_on);
    if (new.parent) |parent| try putUnder(db, arena, id, parent);
    return id;
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Issue {
    const found = try db.first(arena, Issue, "SELECT blocked_reason, slug, issue_type, parent_id FROM issues WHERE item_id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no issue #{d}", .{id});
}

/// Sets the type of an issue, or clears it with null. Anyone may change it.
pub fn setType(db: *Db, arena: Allocator, id: u32, issue_type: ?IssueType, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .issue);
    if ((try get(db, arena, id)).issue_type == issue_type) return;
    try db.run("UPDATE issues SET issue_type = ? WHERE item_id = ?", .{ issue_type, id });
    try items.addEvent(db, id, .{ .kind = .typed, .detail = if (issue_type) |kind| @tagName(kind) else null }, by);
    try items.touch(db, id, by);
}

/// All issues that are not deleted, newest first.
pub fn list(db: *Db, arena: Allocator) ![]Summary {
    return db.all(arena, Summary,
        \\SELECT i.id, i.title, s.state, s.blocked_reason, s.issue_type, s.parent_id,
        \\  (SELECT count(*) FROM comments c WHERE c.item_id = i.id AND c.is_deleted = 0),
        \\  (SELECT count(*) FROM comments c WHERE c.item_id = i.id AND c.is_deleted = 0 AND c.is_resolved = 0 AND c.parent_id IS NULL),
        \\  i.created_at, i.updated_at
        \\FROM items i JOIN issues s ON s.item_id = i.id
        \\WHERE i.is_deleted = 0 ORDER BY i.id DESC
    , .{});
}

// ---- State ----

/// Marks an open issue as blocked, or changes the reason.
pub fn block(db: *Db, arena: Allocator, id: u32, reason: []const u8, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .issue);
    if (item.state != .open) return items.refuseState(db, item, "only an open issue can be blocked");
    const trimmed = std.mem.trim(u8, reason, " \t\r\n");
    if (trimmed.len == 0) return db.refuse(error.InvalidRequest, "the reason is empty", .{});
    try db.run("UPDATE issues SET blocked_reason = ? WHERE item_id = ?", .{ trimmed, id });
    try items.addEvent(db, id, .{ .kind = .blocked, .detail = trimmed }, by);
    try items.touch(db, id, by);
}

pub fn unblock(db: *Db, arena: Allocator, id: u32, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .issue);
    if (item.mark != .blocked) {
        const blocked_by = try blockersOf(arena, try listWaits(db, arena), id);
        if (blocked_by.len > 0) return db.refuse(error.InvalidState, "#{d} waits for #{d}, which is blocked; unblock that", .{ id, blocked_by[0] });
        return items.refuseState(db, item, "it is not blocked");
    }
    try db.run("UPDATE issues SET blocked_reason = NULL WHERE item_id = ?", .{id});
    try items.addEvent(db, id, .{ .kind = .unblocked }, by);
    try items.touch(db, id, by);
}

pub fn reopen(db: *Db, arena: Allocator, id: u32, by: By) !void {
    const item = try items.getLiveOf(db, arena, id, .issue);
    if (item.state != .closed) return items.refuseState(db, item, "only a closed issue can be reopened");
    try db.run("UPDATE issues SET state = 'open', closed_at = NULL WHERE item_id = ?", .{id});
    try items.addEvent(db, id, .{ .kind = .reopened }, by);
    try items.touch(db, id, by);
}

// ---- Branches ----

/// The branches of an issue, oldest first.
pub fn listBranches(db: *Db, arena: Allocator, id: u32) ![]Branch {
    return db.all(arena, Branch, "SELECT branch, base_branch FROM issue_branches WHERE issue_id = ? ORDER BY id", .{id});
}

/// Adds a branch, or changes its base if the issue has it already.
pub fn addBranch(db: *Db, arena: Allocator, id: u32, branch: Branch, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .issue);
    if (try findByBranch(db, arena, branch.name)) |owner| {
        if (owner != id) return db.refuse(error.InvalidState, "{s} is already a branch of #{d}", .{ branch.name, owner });
        return db.run("UPDATE issue_branches SET base_branch = ? WHERE branch = ?", .{ branch.base, branch.name });
    }
    try db.run(
        "INSERT INTO issue_branches (issue_id, branch, base_branch, created_at) VALUES (?, ?, ?, ?)",
        .{ id, branch.name, branch.base, by.at },
    );
    try items.addEvent(db, id, .{ .kind = .branch_started, .detail = branch.name }, by);
    try items.touch(db, id, by);
}

/// Takes a branch off an issue; git keeps the branch. The issue may be deleted,
/// so that another one can have the branch.
pub fn removeBranch(db: *Db, arena: Allocator, id: u32, branch: []const u8, by: By) !void {
    const item = try items.get(db, arena, id);
    if (try findByBranch(db, arena, branch) != id) return db.refuse(error.InvalidState, "{s} is not a branch of #{d}", .{ branch, id });
    try db.run("DELETE FROM issue_branches WHERE branch = ?", .{branch});
    if (!item.is_deleted) try items.touch(db, id, by);
}

pub fn findByBranch(db: *Db, arena: Allocator, branch: []const u8) !?u32 {
    const Row = struct { id: u32 };
    const row = try db.first(arena, Row, "SELECT issue_id FROM issue_branches WHERE branch = ?", .{branch});
    return if (row) |found| found.id else null;
}

// ---- Dependencies ----

/// Replaces what the issue depends on.
pub fn setDependencies(db: *Db, arena: Allocator, id: u32, depends_on: []const u32, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .issue);
    try db.run("DELETE FROM issue_dependencies WHERE issue_id = ?", .{id});
    try addDependencies(db, arena, id, depends_on);
    try items.touch(db, id, by);
}

pub fn addDependency(db: *Db, arena: Allocator, id: u32, other: u32, by: By) !void {
    _ = try items.getLiveOf(db, arena, id, .issue);
    try addDependencies(db, arena, id, &.{other});
    try items.touch(db, id, by);
}

/// Returns whether it depended on `other`.
pub fn removeDependency(db: *Db, arena: Allocator, id: u32, other: u32, by: By) !bool {
    _ = try items.getLiveOf(db, arena, id, .issue);
    const Row = struct { id: u32 };
    const removed = try db.first(
        arena,
        Row,
        "DELETE FROM issue_dependencies WHERE issue_id = ? AND depends_on_id = ? RETURNING issue_id",
        .{ id, other },
    );
    if (removed == null) return false;
    try items.touch(db, id, by);
    return true;
}

fn addDependencies(db: *Db, arena: Allocator, id: u32, depends_on: []const u32) !void {
    for (depends_on) |other| {
        if (other == id) return db.refuse(error.InvalidRequest, "#{d} cannot depend on itself", .{id});
        _ = try items.getLiveOf(db, arena, other, .issue);
        if (try reaches(db, arena, other, id)) {
            return db.refuse(error.InvalidRequest, "#{d} already depends on #{d}, directly or through other issues", .{ other, id });
        }
        try db.run("INSERT OR IGNORE INTO issue_dependencies (issue_id, depends_on_id) VALUES (?, ?)", .{ id, other });
    }
}

/// Whether issue `from` depends on `target`, directly or through others.
fn reaches(db: *Db, arena: Allocator, from: u32, target: u32) !bool {
    const Row = struct { id: u32 };
    return try db.first(arena, Row,
        \\WITH RECURSIVE reached (id) AS (
        \\  SELECT depends_on_id FROM issue_dependencies WHERE issue_id = ?1
        \\  UNION
        \\  SELECT d.depends_on_id FROM issue_dependencies d JOIN reached r ON d.issue_id = r.id
        \\)
        \\SELECT id FROM reached WHERE id = ?2
    , .{ from, target }) != null;
}

/// An open issue that waits for a blocked one, directly or through other open ones.
pub const Wait = struct { id: u32, blocked_by: u32 };

/// Such an issue is blocked too, which no mark of its own says.
pub fn listWaits(db: *Db, arena: Allocator) ![]Wait {
    return db.all(arena, Wait,
        \\WITH RECURSIVE waits (id, blocked_by) AS (
        \\  SELECT d.issue_id, d.depends_on_id
        \\  FROM issue_dependencies d
        \\  JOIN issues b ON b.item_id = d.depends_on_id
        \\  JOIN issues s ON s.item_id = d.issue_id
        \\  WHERE b.blocked_reason IS NOT NULL AND s.state = 'open'
        \\  UNION
        \\  SELECT d.issue_id, w.blocked_by
        \\  FROM issue_dependencies d
        \\  JOIN waits w ON w.id = d.depends_on_id
        \\  JOIN issues s ON s.item_id = d.issue_id
        \\  WHERE s.state = 'open'
        \\)
        \\SELECT id, blocked_by FROM waits ORDER BY id, blocked_by
    , .{});
}

/// The blocked issues that issue `id` waits for.
pub fn blockersOf(arena: Allocator, waits: []const Wait, id: u32) ![]const u32 {
    var found: std.ArrayList(u32) = .empty;
    for (waits) |wait| if (wait.id == id) try found.append(arena, wait.blocked_by);
    return found.items;
}

/// Gives links to issues that wait for a blocked one the mark `blocked`.
pub fn markWaiting(db: *Db, arena: Allocator, refs: []items.Ref) !void {
    for (refs) |ref| {
        if (ref.state == .open and ref.mark == null) break;
    } else return;
    for (try listWaits(db, arena)) |wait| {
        for (refs) |*ref| if (ref.id == wait.id) {
            ref.mark = .blocked;
        };
    }
}

/// Links to issues `i` `s`; `from` is the rest of the query.
pub fn listRefs(db: *Db, arena: Allocator, comptime from: []const u8, args: anytype) ![]items.Ref {
    const refs = try db.all(arena, items.Ref, "SELECT i.id, i.title, s.state, " ++ items.select_issue_mark ++ "\n" ++ from, args);
    try markWaiting(db, arena, refs);
    return refs;
}

pub fn listDependencies(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return listRefs(db, arena,
        \\FROM issue_dependencies d
        \\JOIN items i ON i.id = d.depends_on_id JOIN issues s ON s.item_id = i.id
        \\WHERE d.issue_id = ? AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

/// The issues that depend on this one.
pub fn listDependents(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return listRefs(db, arena,
        \\FROM issue_dependencies d
        \\JOIN items i ON i.id = d.issue_id JOIN issues s ON s.item_id = i.id
        \\WHERE d.depends_on_id = ? AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

// ---- Related issues ----

/// Links two issues that do not wait for each other.
pub fn relate(db: *Db, arena: Allocator, id: u32, other: u32, by: By) !void {
    if (other == id) return db.refuse(error.InvalidRequest, "#{d} cannot be related to itself", .{id});
    _ = try items.getLiveOf(db, arena, id, .issue);
    _ = try items.getLiveOf(db, arena, other, .issue);
    try db.run(
        "INSERT OR IGNORE INTO issue_relations (issue_id, related_id) VALUES (?, ?)",
        .{ @min(id, other), @max(id, other) },
    );
    try items.touch(db, id, by);
}

/// Returns whether they were linked.
pub fn unrelate(db: *Db, arena: Allocator, id: u32, other: u32, by: By) !bool {
    _ = try items.getLiveOf(db, arena, id, .issue);
    const Row = struct { id: u32 };
    const removed = try db.first(
        arena,
        Row,
        "DELETE FROM issue_relations WHERE issue_id = ? AND related_id = ? RETURNING issue_id",
        .{ @min(id, other), @max(id, other) },
    );
    if (removed == null) return false;
    try items.touch(db, id, by);
    return true;
}

pub fn listRelated(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return listRefs(db, arena,
        \\FROM issue_relations r
        \\JOIN items i ON i.id = CASE r.issue_id WHEN ?1 THEN r.related_id ELSE r.issue_id END
        \\JOIN issues s ON s.item_id = i.id
        \\WHERE (r.issue_id = ?1 OR r.related_id = ?1) AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

// ---- Parent and sub-issues ----

/// Puts the issue under `parent`, or takes it from under its parent with null.
/// Returns the parent it had.
pub fn setParent(db: *Db, arena: Allocator, id: u32, parent: ?u32, by: By) !?u32 {
    _ = try items.getLiveOf(db, arena, id, .issue);
    const before = (try get(db, arena, id)).parent_id;
    if (before == parent) return before;
    if (parent) |other| try putUnder(db, arena, id, other) else {
        try db.run("UPDATE issues SET parent_id = NULL WHERE item_id = ?", .{id});
    }
    try items.touch(db, id, by);
    return before;
}

/// Takes `child` from under `id`. Returns whether it was under it.
pub fn removeSubIssue(db: *Db, arena: Allocator, id: u32, child: u32, by: By) !bool {
    _ = try items.getLiveOf(db, arena, id, .issue);
    _ = try items.getLiveOf(db, arena, child, .issue);
    if ((try get(db, arena, child)).parent_id != id) return false;
    _ = try setParent(db, arena, child, null, by);
    return true;
}

/// A parent is a live issue that is not the issue or under it.
fn putUnder(db: *Db, arena: Allocator, id: u32, parent: u32) !void {
    if (parent == id) return db.refuse(error.InvalidRequest, "#{d} cannot be under itself", .{id});
    _ = try items.getLiveOf(db, arena, parent, .issue);
    if (try isUnder(db, arena, parent, id)) {
        return db.refuse(error.InvalidRequest, "#{d} is already under #{d}, directly or through other issues", .{ parent, id });
    }
    try db.run("UPDATE issues SET parent_id = ? WHERE item_id = ?", .{ parent, id });
}

/// Whether issue `id` is under `ancestor`, directly or through others.
fn isUnder(db: *Db, arena: Allocator, id: u32, ancestor: u32) !bool {
    const Row = struct { id: u32 };
    return try db.first(arena, Row,
        \\WITH RECURSIVE above (id) AS (
        \\  SELECT parent_id FROM issues WHERE item_id = ?1 AND parent_id IS NOT NULL
        \\  UNION
        \\  SELECT s.parent_id FROM issues s JOIN above a ON s.item_id = a.id WHERE s.parent_id IS NOT NULL
        \\)
        \\SELECT id FROM above WHERE id = ?2
    , .{ id, ancestor }) != null;
}

pub fn findParent(db: *Db, arena: Allocator, id: u32) !?items.Ref {
    const found = try listRefs(db, arena,
        \\FROM issues c
        \\JOIN items i ON i.id = c.parent_id JOIN issues s ON s.item_id = i.id
        \\WHERE c.item_id = ? AND i.is_deleted = 0
    , .{id});
    return if (found.len > 0) found[0] else null;
}

pub fn listSubIssues(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return listRefs(db, arena,
        \\FROM issues s JOIN items i ON i.id = s.item_id
        \\WHERE s.parent_id = ? AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

pub fn countClosed(refs: []const items.Ref) usize {
    var count: usize = 0;
    for (refs) |ref| count += @intFromBool(ref.state == .closed);
    return count;
}

pub fn listProposals(db: *Db, arena: Allocator, id: u32) ![]items.Ref {
    return db.all(arena, items.Ref, proposals.select_refs ++
        \\FROM proposal_issues l
        \\JOIN items i ON i.id = l.proposal_id JOIN proposals p ON p.item_id = i.id
        \\WHERE l.issue_id = ? AND i.is_deleted = 0 ORDER BY i.id
    , .{id});
}

// ---- Edited files ----

/// Counts an edit of a file made while the issue's branch was checked out.
pub fn recordEdit(db: *Db, id: u32, path: []const u8, at: []const u8) !void {
    try db.run(
        \\INSERT INTO edited_files (issue_id, path, edit_count, last_edited_at) VALUES (?, ?, 1, ?)
        \\ON CONFLICT (issue_id, path) DO UPDATE SET edit_count = edit_count + 1, last_edited_at = excluded.last_edited_at
    , .{ id, path, at });
}

pub fn countEditedFiles(db: *Db, arena: Allocator, id: u32) !u32 {
    const row = try db.first(arena, struct { count: u32 }, "SELECT count(*) FROM edited_files WHERE issue_id = ?", .{id});
    return if (row) |found| found.count else 0;
}
