//! What issues and proposals share: texts, states, events, reactions and requests.

const std = @import("std");
const comments = @import("comments.zig");
const db_mod = @import("../db.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Kind = enum {
    issue,
    proposal,

    /// The lh command for items of this kind: `lh issue` or `lh pr`.
    pub fn command(kind: Kind) []const u8 {
        return switch (kind) {
            .issue => "issue",
            .proposal => "pr",
        };
    }
};
pub const State = enum { open, closed };

/// Which states a list shows.
pub const StateFilter = enum {
    open,
    closed,
    all,

    pub fn matches(filter: StateFilter, state: State) bool {
        return switch (filter) {
            .open => state == .open,
            .closed => state == .closed,
            .all => true,
        };
    }
};

/// What an item is besides its state: a blocked issue and a draft proposal are
/// open, a merged proposal is closed. A published proposal is open until it is
/// closed.
pub const Mark = enum { blocked, draft, merged, published };

/// The mark of an issue `s`, of a proposal `p`, or of either, as a column.
pub const select_issue_mark = "CASE WHEN s.blocked_reason IS NOT NULL THEN 'blocked' END";
pub const select_proposal_mark = "CASE WHEN p.is_draft = 1 THEN 'draft' WHEN p.merge_commit IS NOT NULL THEN 'merged' " ++
    "WHEN p.published_url IS NOT NULL THEN 'published' END";
const select_mark = "coalesce(" ++ select_issue_mark ++ ", " ++ select_proposal_mark ++ ")";

pub const Item = struct {
    id: u32,
    kind: Kind,
    state: State,
    mark: ?Mark,
    title: []const u8,
    body: []const u8,
    author: Author,
    /// How many times the text was edited.
    revision: u32,
    is_deleted: bool,
    created_at: []const u8,
    updated_at: []const u8,
};

/// Another item, as shown in a link to it.
pub const Ref = struct { id: u32, title: []const u8, state: State, mark: ?Mark };

pub const EventKind = enum {
    approved,
    changes_requested,
    verdict_withdrawn,
    resolved,
    unresolved,
    blocked,
    unblocked,
    closed,
    reopened,
    readied,
    drafted,
    merged,
    /// The proposal was published as a pull request (`detail`, its URL and the
    /// base branch on GitHub, split by a space; older events have only the URL).
    published,
    /// The proposal merges into another branch (`detail`, the branch before and
    /// the new one, split by a space). Verdicts before it no longer count.
    base_changed,
    branch_started,
    branch_deleted,
    deleted,
    asked,
    ask_cancelled,
    seen,
    /// The issue type was set (`detail`) or cleared (no detail).
    typed,
    /// A label (`detail`, its name then) was added to the issue.
    labeled,
    /// A label (`detail`) was taken off the issue.
    unlabeled,
};

pub const Event = struct {
    id: u32,
    kind: EventKind,
    /// Number of the comment it is about.
    comment: ?u32,
    commit: ?[]const u8,
    detail: ?[]const u8,
    author: Author,
    created_at: []const u8,
};

pub const Revision = struct {
    /// Null for a comment.
    title: ?[]const u8,
    body: []const u8,
    /// Who edited or deleted it.
    replaced_by: Author,
    replaced_at: []const u8,
};

pub const ReactionKind = enum { ok, not_sure, explain, what, done };
pub const Reaction = struct { comment: ?u32, kind: ReactionKind, author: Author };

/// First and last commit of a proposal, kept when it is finished.
pub const Commits = struct {
    /// Where the branch left the base branch.
    base: []const u8,
    head: []const u8,

    /// Whether the base branch, now at `base_tip`, has commits that the branch does
    /// not. Null: the proposal is closed or the base branch is gone.
    pub fn isBehind(commits: Commits, base_tip: ?[]const u8) bool {
        return if (base_tip) |tip| !std.mem.eql(u8, commits.base, tip) else false;
    }
};

pub fn find(db: *Db, arena: Allocator, id: u32) !?Item {
    return db.first(arena, Item,
        \\SELECT i.id, i.kind, coalesce(s.state, p.state),
    ++ select_mark ++
        \\, i.title, i.body, i.author_kind, i.author,
        \\  (SELECT count(*) FROM revisions r WHERE r.item_id = i.id AND r.comment_id IS NULL),
        \\  i.is_deleted, i.created_at, i.updated_at
        \\FROM items i
        \\LEFT JOIN issues s ON s.item_id = i.id
        \\LEFT JOIN proposals p ON p.item_id = i.id
        \\WHERE i.id = ?
    , .{id});
}

/// Null if there is no such item.
pub fn findKind(db: *Db, arena: Allocator, id: u32) !?Kind {
    const Row = struct { kind: Kind };
    const row = try db.first(arena, Row, "SELECT kind FROM items WHERE id = ?", .{id});
    return if (row) |found| found.kind else null;
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Item {
    return try find(db, arena, id) orelse db.refuse(error.NotFound, "there is no #{d}", .{id});
}

/// An item that can be changed: it is not deleted.
pub fn getLive(db: *Db, arena: Allocator, id: u32) !Item {
    const item = try get(db, arena, id);
    if (item.is_deleted) return db.refuse(error.InvalidState, "#{d} is deleted", .{id});
    return item;
}

pub fn getLiveOf(db: *Db, arena: Allocator, id: u32, kind: Kind) !Item {
    const item = try getLive(db, arena, id);
    if (item.kind != kind) {
        const name = if (kind == .issue) "an issue" else "a proposal";
        return db.refuse(error.InvalidRequest, "#{d} is not {s}", .{ id, name });
    }
    return item;
}

/// Where the files of an item are: the last commit of a finished proposal, or
/// the newest branch.
pub fn findGitRef(db: *Db, arena: Allocator, id: u32) !?[]const u8 {
    const Row = struct { ref: ?[]const u8 };
    const row = try db.first(arena, Row,
        \\SELECT coalesce(
        \\  (SELECT coalesce(head_commit, branch) FROM proposals WHERE item_id = ?1),
        \\  (SELECT branch FROM issue_branches WHERE issue_id = ?1 ORDER BY id DESC LIMIT 1)
        \\)
    , .{id});
    return if (row) |found| found.ref else null;
}

/// Adds the part all items have. The caller adds the issue or the proposal.
pub fn insert(db: *Db, kind: Kind, title: []const u8, body: []const u8, by: By) !u32 {
    const trimmed = try checkTitle(db, title);
    try db.run(
        \\INSERT INTO items (kind, title, body, author_kind, author, created_at, updated_at)
        \\VALUES (?, ?, ?, ?, ?, ?6, ?6)
    , .{ kind, trimmed, body, by.author.kind, by.author.name, by.at });
    return db.lastId();
}

fn checkTitle(db: *Db, title: []const u8) ![]const u8 {
    const trimmed = std.mem.trim(u8, title, " \t");
    for (trimmed) |c| {
        if (std.ascii.isControl(c)) return db.refuse(error.InvalidRequest, "the title must be a single line", .{});
    }
    if (trimmed.len == 0) return db.refuse(error.InvalidRequest, "the title is empty", .{});
    return trimmed;
}

/// Moves "last updated" to now.
pub fn touch(db: *Db, id: u32, by: By) !void {
    try db.run("UPDATE items SET updated_at = ? WHERE id = ?", .{ by.at, id });
}

pub fn checkAuthor(db: *Db, author: Author, by: By) !void {
    if (!author.eql(by.author)) return db.refuse(error.NotAuthor, "only {s} can change it", .{author.name});
}

/// The author edits the text, and a human also edits what an agent wrote.
pub fn checkEditor(db: *Db, author: Author, by: By) !void {
    if (author.eql(by.author)) return;
    return switch (author.kind) {
        .agent => if (by.author.kind == .human) {} else db.refuse(error.NotAuthor, "only {s} or a human can edit it", .{author.name}),
        .human => db.refuse(error.NotAuthor, "only {s} can edit it", .{author.name}),
    };
}

// ---- Text ----

pub const Edit = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,
    /// The revision the new text was made from. Null skips the check.
    revision: ?u32 = null,
};

pub fn edit(db: *Db, arena: Allocator, id: u32, change: Edit, by: By) !void {
    const item = try getLive(db, arena, id);
    try checkEditor(db, item.author, by);
    if (change.revision) |seen| {
        if (seen != item.revision) return db.refuse(error.EditConflict, "the text was changed after you opened it", .{});
    }
    const title = if (change.title) |title| try checkTitle(db, title) else item.title;
    const body = change.body orelse item.body;
    if (std.mem.eql(u8, title, item.title) and std.mem.eql(u8, body, item.body)) return;
    try keepText(db, item, by);
    try db.run("UPDATE items SET title = ?, body = ?, updated_at = ? WHERE id = ?", .{ title, body, by.at, id });
}

fn keepText(db: *Db, item: Item, by: By) !void {
    try db.run(
        "INSERT INTO revisions (item_id, title, body, replaced_by_kind, replaced_by, replaced_at) VALUES (?, ?, ?, ?, ?, ?)",
        .{ item.id, item.title, item.body, by.author.kind, by.author.name, by.at },
    );
}

/// Marks the item as deleted and closes it. Its texts stay in the history.
/// `commits` is for a proposal whose branch exists.
pub fn delete(db: *Db, arena: Allocator, id: u32, commits: ?Commits, by: By) !void {
    const item = try getLive(db, arena, id);
    try checkAuthor(db, item.author, by);
    const Dependent = struct { id: u32 };
    const dependents = try db.all(arena, Dependent,
        \\SELECT d.issue_id FROM issue_dependencies d JOIN items i ON i.id = d.issue_id
        \\WHERE d.depends_on_id = ? AND i.is_deleted = 0 ORDER BY d.issue_id
    , .{id});
    if (dependents.len > 0) return db.refuse(error.HasDependents, "{s} depends on #{d}", .{ try joinIds(arena, dependents), id });
    const children = try db.all(arena, Dependent,
        \\SELECT s.item_id FROM issues s JOIN items i ON i.id = s.item_id
        \\WHERE s.parent_id = ? AND i.is_deleted = 0 ORDER BY s.item_id
    , .{id});
    if (children.len > 0) return db.refuse(error.HasDependents, "#{d} has sub-issues: {s}", .{ id, try joinIds(arena, children) });
    try keepText(db, item, by);
    if (item.state == .open) try close(db, arena, id, commits, by);
    try db.run("UPDATE items SET is_deleted = 1, updated_at = ? WHERE id = ?", .{ by.at, id });
    try addEvent(db, id, .{ .kind = .deleted }, by);
}

/// "#3, #5"
fn joinIds(arena: Allocator, rows: anytype) ![]const u8 {
    var list: std.ArrayList(u8) = .empty;
    for (rows, 0..) |row, i| try list.print(arena, "{s}#{d}", .{ if (i > 0) ", " else "", row.id });
    return list.items;
}

/// The texts before each edit and before the deletion, oldest first.
pub fn listRevisions(db: *Db, arena: Allocator, id: u32) ![]Revision {
    return db.all(arena, Revision,
        \\SELECT title, body, replaced_by_kind, replaced_by, replaced_at FROM revisions
        \\WHERE item_id = ? AND comment_id IS NULL ORDER BY id
    , .{id});
}

// ---- State ----

/// The state with its mark, such as "closed (merged)".
pub fn describe(state: State, mark: ?Mark) []const u8 {
    return switch (mark orelse return @tagName(state)) {
        .blocked => "open (blocked)",
        .draft => "open (draft)",
        .merged => "closed (merged)",
        .published => if (state == .open) "open (published)" else "closed (published)",
    };
}

/// Refuses a change that the state or the mark of the item does not allow.
pub fn refuseState(db: *Db, item: Item, comptime rule: []const u8) error{ OutOfMemory, InvalidState } {
    return db.refuse(error.InvalidState, "#{d} is {s}; " ++ rule, .{ item.id, describe(item.state, item.mark) });
}

/// `commits` is for a proposal whose branch exists.
pub fn close(db: *Db, arena: Allocator, id: u32, commits: ?Commits, by: By) !void {
    const item = try getLive(db, arena, id);
    if (item.state == .closed) return refuseState(db, item, "it is closed already");
    switch (item.kind) {
        .issue => try db.run(
            "UPDATE issues SET state = 'closed', blocked_reason = NULL, closed_at = ? WHERE item_id = ?",
            .{ by.at, id },
        ),
        .proposal => try db.run(
            "UPDATE proposals SET state = 'closed', is_draft = 0, finished_at = ?, base_commit = ?, head_commit = ? WHERE item_id = ?",
            .{ by.at, if (commits) |c| c.base else null, if (commits) |c| c.head else null, id },
        ),
    }
    // What `reopen` gives back.
    const before = if (item.mark) |mark| @tagName(mark) else "open";
    try addEvent(db, id, .{ .kind = .closed, .detail = before }, by);
    try touch(db, id, by);
}

// ---- Events ----

pub const NewEvent = struct {
    kind: EventKind,
    /// The comment's row, not its number.
    comment_id: ?u32 = null,
    commit: ?[]const u8 = null,
    detail: ?[]const u8 = null,
};

pub fn addEvent(db: *Db, id: u32, event: NewEvent, by: By) !void {
    try db.run(
        \\INSERT INTO events (item_id, kind, comment_id, commit_hash, detail, author_kind, author, created_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    , .{ id, event.kind, event.comment_id, event.commit, event.detail, by.author.kind, by.author.name, by.at });
}

pub const select_events =
    \\SELECT e.id, e.kind, c.number, e.commit_hash, e.detail, e.author_kind, e.author, e.created_at
    \\FROM events e LEFT JOIN comments c ON c.id = e.comment_id
    \\
;

pub fn listEvents(db: *Db, arena: Allocator, id: u32) ![]Event {
    return db.all(arena, Event, select_events ++ "WHERE e.item_id = ? ORDER BY e.id", .{id});
}

// ---- Requests to agents ----

/// A request that waits for an agent to see it.
pub const Request = struct {
    /// Its event.
    id: u32,
    item: u32,
    kind: Kind,
    title: []const u8,
    note: ?[]const u8,
    author: Author,
    created_at: []const u8,
};

const select_requests =
    \\SELECT e.id, e.item_id, i.kind, i.title, e.detail, e.author_kind, e.author, e.created_at
    \\FROM events e JOIN items i ON i.id = e.item_id
    \\WHERE e.kind = 'asked' AND i.is_deleted = 0 AND NOT EXISTS (
    \\  SELECT 1 FROM events later
    \\  WHERE later.item_id = e.item_id AND later.id > e.id AND later.kind IN ('ask_cancelled', 'seen')
    \\)
    \\
;

/// The requests that wait, oldest first.
pub fn listRequests(db: *Db, arena: Allocator) ![]Request {
    return db.all(arena, Request, select_requests ++ "ORDER BY e.id", .{});
}

pub fn findRequest(db: *Db, arena: Allocator, id: u32) !?Request {
    return db.first(arena, Request, select_requests ++ "AND e.item_id = ?", .{id});
}

/// Asks an agent to look at the item. One request can wait at a time.
pub fn ask(db: *Db, arena: Allocator, id: u32, note: []const u8, by: By) !void {
    _ = try getLive(db, arena, id);
    if (try findRequest(db, arena, id) != null) return db.refuse(error.InvalidState, "a request for #{d} is waiting already", .{id});
    const trimmed = std.mem.trim(u8, note, " \t\r\n");
    try addEvent(db, id, .{ .kind = .asked, .detail = if (trimmed.len > 0) trimmed else null }, by);
}

pub fn cancelAsk(db: *Db, arena: Allocator, id: u32, by: By) !void {
    _ = try getLive(db, arena, id);
    if (try findRequest(db, arena, id) == null) return db.refuse(error.InvalidState, "no request for #{d} is waiting", .{id});
    try addEvent(db, id, .{ .kind = .ask_cancelled }, by);
}

// ---- Reactions ----

/// One person has one reaction on a text; a new one replaces it. `number` is the
/// comment's, or null for the item.
pub fn react(db: *Db, arena: Allocator, id: u32, number: ?u32, kind: ReactionKind, by: By) !void {
    const comment_id = try reactionTarget(db, arena, id, number);
    try db.run(
        "DELETE FROM reactions WHERE item_id = ? AND comment_id IS ? AND author_kind = ? AND author = ?",
        .{ id, comment_id, by.author.kind, by.author.name },
    );
    try db.run(
        "INSERT INTO reactions (item_id, comment_id, kind, author_kind, author, created_at) VALUES (?, ?, ?, ?, ?, ?)",
        .{ id, comment_id, kind, by.author.kind, by.author.name, by.at },
    );
}

/// Returns whether there was such a reaction.
pub fn unreact(db: *Db, arena: Allocator, id: u32, number: ?u32, kind: ReactionKind, by: By) !bool {
    const comment_id = try reactionTarget(db, arena, id, number);
    const Row = struct { id: u32 };
    return try db.first(
        arena,
        Row,
        "DELETE FROM reactions WHERE item_id = ? AND comment_id IS ? AND kind = ? AND author_kind = ? AND author = ? RETURNING item_id",
        .{ id, comment_id, kind, by.author.kind, by.author.name },
    ) != null;
}

fn reactionTarget(db: *Db, arena: Allocator, id: u32, number: ?u32) !?u32 {
    _ = try getLive(db, arena, id);
    return if (number) |n| (try comments.getLive(db, arena, id, n)).row else null;
}

pub fn listReactions(db: *Db, arena: Allocator, id: u32) ![]Reaction {
    return db.all(arena, Reaction,
        \\SELECT c.number, r.kind, r.author_kind, r.author
        \\FROM reactions r LEFT JOIN comments c ON c.id = r.comment_id
        \\WHERE r.item_id = ? ORDER BY r.id
    , .{id});
}

/// What the dashboard shows of a project.
pub const Summary = struct {
    open_issues: u32,
    open_proposals: u32,
    /// When an item, a comment or a run last changed. Null in a new project.
    last_activity_at: ?[]const u8,
};

pub fn summary(db: *Db, arena: Allocator) !Summary {
    const found = try db.first(arena, Summary,
        \\SELECT
        \\  (SELECT count(*) FROM issues s JOIN items i ON i.id = s.item_id WHERE s.state = 'open' AND i.is_deleted = 0),
        \\  (SELECT count(*) FROM proposals p JOIN items i ON i.id = p.item_id WHERE p.state = 'open' AND i.is_deleted = 0),
        \\  (SELECT max(t) FROM (
        \\    SELECT max(updated_at) AS t FROM items
        \\    UNION ALL SELECT max(created_at) FROM comments
        \\    UNION ALL SELECT max(started_at) FROM runs
        \\    UNION ALL SELECT max(finished_at) FROM runs))
    , .{});
    return found orelse error.UnexpectedValue;
}
