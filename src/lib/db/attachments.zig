//! Files attached to issues and proposals. Attachments with the same content
//! share one row of `files`.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");

const Allocator = std.mem.Allocator;
const Author = db_mod.Author;
const Blob = db_mod.Blob;
const By = db_mod.By;
const Db = db_mod.Db;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const max_size = 100 << 20;
/// Stored files depend on it: a change needs a new schema version.
const part_size = 1 << 20;

pub const Attachment = struct {
    id: u32,
    item: u32,
    name: []const u8,
    media_type: []const u8,
    /// Its row in `files`.
    file: u32,
    size: u64,
    author: Author,
};

pub const New = struct {
    name: []const u8,
    media_type: []const u8,
    content: []const u8,
};

const select =
    \\SELECT a.id, a.item_id, a.name, a.media_type, a.file_id, f.size, a.author_kind, a.author
    \\FROM attachments a JOIN files f ON f.id = a.file_id
    \\
;

const Id = struct { id: u32 };

pub fn add(db: *Db, arena: Allocator, item_id: u32, new: New, by: By) !u32 {
    _ = try items.getLive(db, arena, item_id);
    if (new.content.len > max_size) return db.refuse(error.FileTooLarge, "a file can be 100 MB at most", .{});
    const file = try store(db, arena, new.content);
    try db.run(
        \\INSERT INTO attachments (item_id, file_id, name, media_type, author_kind, author, created_at)
        \\VALUES (?, ?, ?, ?, ?, ?, ?)
    , .{ item_id, file, new.name, new.media_type, by.author.kind, by.author.name, by.at });
    const id = try db.lastId();
    try items.touch(db, item_id, by);
    return id;
}

fn store(db: *Db, arena: Allocator, content: []const u8) !u32 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(content, &digest, .{});
    const sha256 = std.fmt.bytesToHex(digest, .lower);
    if (try db.first(arena, Id, "SELECT id FROM files WHERE sha256 = ?", .{&sha256})) |same| return same.id;
    try db.run("INSERT INTO files (sha256, size) VALUES (?, ?)", .{ &sha256, content.len });
    const id = try db.lastId();
    var parts = std.mem.window(u8, content, part_size, part_size);
    var number: u32 = 0;
    while (parts.next()) |part| : (number += 1) {
        try db.run("INSERT INTO file_parts (file_id, number, data) VALUES (?, ?, ?)", .{ id, number, Blob{ .bytes = part } });
    }
    return id;
}

pub fn list(db: *Db, arena: Allocator, item_id: u32) ![]Attachment {
    return db.all(arena, Attachment, select ++ "WHERE a.item_id = ? ORDER BY a.id", .{item_id});
}

pub fn get(db: *Db, arena: Allocator, id: u32) !Attachment {
    return try db.first(arena, Attachment, select ++ "WHERE a.id = ?", .{id}) orelse
        db.refuse(error.NotFound, "there is no attachment {d}", .{id});
}

pub fn read(db: *Db, arena: Allocator, attachment: Attachment) ![]const u8 {
    const content = try arena.alloc(u8, @intCast(attachment.size));
    var writer: std.Io.Writer = .fixed(content);
    try write(db, attachment, .{ .start = 0, .end = attachment.size }, &writer);
    return content;
}

/// `end` is after the last byte and at most the size.
pub const Range = struct { start: u64, end: u64 };

/// Has only one part in memory at a time. Fails with `UnexpectedValue` if the
/// file is deleted meanwhile.
pub fn write(db: *Db, attachment: Attachment, range: Range, writer: *std.Io.Writer) !void {
    const Row = struct { data: Blob };
    var part_arena: std.heap.ArenaAllocator = .init(db.gpa);
    defer part_arena.deinit();
    var at = range.start;
    while (at < range.end) {
        _ = part_arena.reset(.retain_capacity);
        const row = try db.first(
            part_arena.allocator(),
            Row,
            "SELECT data FROM file_parts WHERE file_id = ? AND number = ?",
            .{ attachment.file, at / part_size },
        ) orelse return error.UnexpectedValue;
        const part = row.data.bytes;
        const from: usize = @intCast(at % part_size);
        if (from >= part.len) return error.UnexpectedValue;
        const wanted = part[from..@intCast(@min(part.len, from + range.end - at))];
        try writer.writeAll(wanted);
        at += wanted.len;
    }
}

/// The content goes too if no other attachment has it.
pub fn delete(db: *Db, arena: Allocator, id: u32, by: By) !void {
    const attachment = try get(db, arena, id);
    _ = try items.getLive(db, arena, attachment.item);
    try items.checkAuthor(db, attachment.author, by);
    try db.run("DELETE FROM attachments WHERE id = ?", .{id});
    try db.run(
        "DELETE FROM files WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM attachments WHERE file_id = ?1)",
        .{attachment.file},
    );
    try items.touch(db, attachment.item, by);
}
