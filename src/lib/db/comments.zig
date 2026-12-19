//! Comments and replies of issues and proposals.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Comment = struct {
    /// Its row in the database; people use `number`.
    row: u32,
    number: u32,
    /// Number of the comment it replies to.
    parent: ?u32,
    category: ?[]const u8,
    body: []const u8,
    commit: ?[]const u8,
    path: ?[]const u8,
    line: ?u32,
    is_resolved: bool,
    is_deleted: bool,
    author: Author,
    /// How many times the text was edited.
    revision: u32,
    created_at: []const u8,

    pub fn isUnresolved(comment: Comment) bool {
        return comment.parent == null and !comment.is_resolved and !comment.is_deleted;
    }
};

pub const New = struct {
    body: []const u8,
    /// Number of the comment it replies to. A reply to a reply joins the same thread.
    parent: ?u32 = null,
    category: ?[]const u8 = null,
    commit: ?[]const u8 = null,
    path: ?[]const u8 = null,
    line: ?u32 = null,
};

const select =
    \\SELECT c.id, c.number, (SELECT p.number FROM comments p WHERE p.id = c.parent_id), c.category, c.body,
    \\  c.commit_hash, c.path, c.line, c.is_resolved, c.is_deleted, c.author_kind, c.author,
    \\  (SELECT count(*) FROM revisions r WHERE r.comment_id = c.id), c.created_at
    \\FROM comments c
    \\
;

pub fn list(db: *Db, arena: Allocator, item_id: u32) ![]Comment {
    return db.all(arena, Comment, select ++ "WHERE c.item_id = ? ORDER BY c.number", .{item_id});
}

pub fn get(db: *Db, arena: Allocator, item_id: u32, number: u32) !Comment {
    const found = try db.first(arena, Comment, select ++ "WHERE c.item_id = ? AND c.number = ?", .{ item_id, number });
    return found orelse db.refuse(error.NotFound, "there is no #{d}.{d}", .{ item_id, number });
}

/// A comment that can be changed: neither it nor its item is deleted.
pub fn getLive(db: *Db, arena: Allocator, item_id: u32, number: u32) !Comment {
    _ = try items.getLive(db, arena, item_id);
    const comment = try get(db, arena, item_id, number);
    if (comment.is_deleted) return db.refuse(error.InvalidState, "#{d}.{d} is deleted", .{ item_id, number });
    return comment;
}

/// Returns the number of the new comment.
pub fn add(db: *Db, arena: Allocator, item_id: u32, new: New, by: By) !u32 {
    _ = try items.getLive(db, arena, item_id);
    const body = try checkBody(db, new.body);
    const parent_row: ?u32 = if (new.parent) |number| blk: {
        const target = try get(db, arena, item_id, number);
        const first = if (target.parent) |thread| try get(db, arena, item_id, thread) else target;
        break :blk first.row;
    } else null;

    const Number = struct { number: u32 };
    const next = try db.first(arena, Number, "SELECT next_comment_number FROM items WHERE id = ?", .{item_id});
    const number = (next orelse return error.UnexpectedValue).number;
    try db.run(
        \\INSERT INTO comments (item_id, number, parent_id, category, body, commit_hash, path, line, author_kind, author, created_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    , .{ item_id, number, parent_row, new.category, body, new.commit, new.path, new.line, by.author.kind, by.author.name, by.at });
    try db.run("UPDATE items SET next_comment_number = ?, updated_at = ? WHERE id = ?", .{ number + 1, by.at, item_id });
    return number;
}

fn checkBody(db: *Db, body: []const u8) ![]const u8 {
    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    if (trimmed.len == 0) return db.refuse(error.InvalidRequest, "the comment is empty", .{});
    return trimmed;
}

/// `revision` is the one the new text was made from; null skips the check.
pub fn edit(db: *Db, arena: Allocator, item_id: u32, number: u32, new_body: []const u8, revision: ?u32, by: By) !void {
    const comment = try getLive(db, arena, item_id, number);
    try items.checkEditor(db, comment.author, by);
    if (revision) |seen| {
        if (seen != comment.revision) return db.refuse(error.EditConflict, "the text was changed after you opened it", .{});
    }
    const body = try checkBody(db, new_body);
    if (std.mem.eql(u8, body, comment.body)) return;
    try keepText(db, item_id, comment, by);
    try db.run("UPDATE comments SET body = ? WHERE id = ?", .{ body, comment.row });
    try items.touch(db, item_id, by);
}

fn keepText(db: *Db, item_id: u32, comment: Comment, by: By) !void {
    try db.run(
        "INSERT INTO revisions (item_id, comment_id, body, replaced_by_kind, replaced_by, replaced_at) VALUES (?, ?, ?, ?, ?, ?)",
        .{ item_id, comment.row, comment.body, by.author.kind, by.author.name, by.at },
    );
}

/// Marks the comment as deleted. Its replies stay.
pub fn delete(db: *Db, arena: Allocator, item_id: u32, number: u32, by: By) !void {
    const comment = try getLive(db, arena, item_id, number);
    try items.checkAuthor(db, comment.author, by);
    try keepText(db, item_id, comment, by);
    try db.run("UPDATE comments SET is_deleted = 1 WHERE id = ?", .{comment.row});
    try items.addEvent(db, item_id, .{ .kind = .deleted, .comment_id = comment.row }, by);
    try items.touch(db, item_id, by);
}

/// Resolves a thread or opens it again. `commit` is the newest one of the proposal.
/// Nothing happens if it is in that state already.
pub fn setResolved(db: *Db, arena: Allocator, item_id: u32, number: u32, is_resolved: bool, commit: ?[]const u8, by: By) !void {
    const comment = try getLive(db, arena, item_id, number);
    if (comment.parent) |parent| {
        return db.refuse(error.InvalidRequest, "#{d}.{d} is a reply; use #{d}.{d}", .{ item_id, number, item_id, parent });
    }
    if (comment.is_resolved == is_resolved) return;
    try db.run("UPDATE comments SET is_resolved = ? WHERE id = ?", .{ is_resolved, comment.row });
    const kind: items.EventKind = if (is_resolved) .resolved else .unresolved;
    try items.addEvent(db, item_id, .{ .kind = kind, .comment_id = comment.row, .commit = commit }, by);
    try items.touch(db, item_id, by);
}

/// The texts before each edit and before the deletion, oldest first.
pub fn listRevisions(db: *Db, arena: Allocator, item_id: u32, number: u32) ![]items.Revision {
    const comment = try get(db, arena, item_id, number);
    return db.all(arena, items.Revision, "SELECT title, body, replaced_by_kind, replaced_by, replaced_at FROM revisions WHERE comment_id = ? ORDER BY id", .{comment.row});
}
