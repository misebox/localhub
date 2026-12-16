//! Files attached to issues and proposals. The database has their names; the
//! contents are in `.localhub/files/<SHA-256>`.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Attachment = struct {
    id: u32,
    item: u32,
    name: []const u8,
    media_type: []const u8,
    size: u64,
    sha256: []const u8,
    author: Author,
};

pub const New = struct {
    name: []const u8,
    media_type: []const u8,
    size: u64,
    sha256: []const u8,
};

const select = "SELECT id, item_id, name, media_type, size, sha256, author_kind, author FROM attachments ";

pub fn add(db: *Db, arena: Allocator, item_id: u32, new: New, by: By) !u32 {
    _ = try items.getLive(db, arena, item_id);
    try db.run(
        \\INSERT INTO attachments (item_id, name, media_type, size, sha256, author_kind, author, created_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    , .{ item_id, new.name, new.media_type, new.size, new.sha256, by.author.kind, by.author.name, by.at });
    const id = try db.lastId();
    try items.touch(db, item_id, by);
    return id;
}

pub fn list(db: *Db, arena: Allocator, item_id: u32) ![]Attachment {
    return db.all(arena, Attachment, select ++ "WHERE item_id = ? ORDER BY id", .{item_id});
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Attachment {
    return try db.first(arena, Attachment, select ++ "WHERE id = ?", .{id}) orelse
        db.refuse(error.NotFound, "there is no attachment {d}", .{id});
}

/// Returns the SHA-256 of the content if no other attachment has it.
pub fn delete(db: *Db, arena: Allocator, id: u32, by: By) !?[]const u8 {
    const attachment = try get(db, arena, id);
    _ = try items.getLive(db, arena, attachment.item);
    try items.checkAuthor(db, attachment.author, by);
    try db.run("DELETE FROM attachments WHERE id = ?", .{id});
    try items.touch(db, attachment.item, by);
    const others = try db.first(arena, Attachment, select ++ "WHERE sha256 = ?", .{attachment.sha256});
    return if (others == null) attachment.sha256 else null;
}
