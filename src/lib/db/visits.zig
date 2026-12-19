//! When an agent last looked at an item, and what others changed since.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;

pub const Text = struct { title: []const u8, body: []const u8 };

/// Changes by others at `since` or later. Those in the same second are in it,
/// as they may have come after the visit.
pub const Changes = struct {
    since: []const u8,
    /// The title and the body before, if one was edited.
    old_text: ?Text,
    /// Numbers of the comments.
    new_comments: []const u32,
    edited_comments: []const u32,
    events: []const items.Event,
};

/// Null if the agent has neither looked at the item nor written in it.
pub fn changesFor(db: *Db, arena: Allocator, id: u32, by: By) !?Changes {
    const since = try lastVisit(db, arena, id, by) orelse return null;
    return .{
        .since = since,
        .old_text = try db.first(arena, Text,
            \\SELECT r.title, r.body FROM revisions r JOIN items i ON i.id = r.item_id
            \\WHERE i.id = ?1 AND r.comment_id IS NULL AND r.replaced_at >= ?2 AND i.is_deleted = 0
            \\  AND NOT (r.replaced_by_kind = ?3 AND r.replaced_by = ?4)
            \\ORDER BY r.id LIMIT 1
        , .{ id, since, by.author.kind, by.author.name }),
        .new_comments = try listNumbers(db, arena,
            \\SELECT number FROM comments
            \\WHERE item_id = ?1 AND created_at >= ?2 AND is_deleted = 0 AND NOT (author_kind = ?3 AND author = ?4)
            \\ORDER BY number
        , id, since, by),
        .edited_comments = try listNumbers(db, arena,
            \\SELECT number FROM comments c
            \\WHERE item_id = ?1 AND created_at < ?2 AND is_deleted = 0
            \\  AND EXISTS (SELECT 1 FROM revisions r WHERE r.comment_id = c.id AND r.replaced_at >= ?2
            \\    AND NOT (r.replaced_by_kind = ?3 AND r.replaced_by = ?4))
            \\ORDER BY number
        , id, since, by),
        .events = try db.all(arena, items.Event, items.select_events ++
            \\WHERE e.item_id = ?1 AND e.created_at >= ?2 AND NOT (e.author_kind = ?3 AND e.author = ?4)
            \\  AND e.kind NOT IN ('asked', 'ask_cancelled', 'seen')
            \\ORDER BY e.id
        , .{ id, since, by.author.kind, by.author.name }),
    };
}

fn listNumbers(db: *Db, arena: Allocator, sql: []const u8, id: u32, since: []const u8, by: By) ![]const u32 {
    const rows = try db.all(arena, struct { number: u32 }, sql, .{ id, since, by.author.kind, by.author.name });
    const numbers = try arena.alloc(u32, rows.len);
    for (rows, numbers) |row, *number| number.* = row.number;
    return numbers;
}

/// Writing in the item counts as a visit.
fn lastVisit(db: *Db, arena: Allocator, id: u32, by: By) !?[]const u8 {
    const row = try db.first(arena, struct { at: ?[]const u8 },
        \\SELECT max(at) FROM (
        \\  SELECT visited_at AS at FROM visits WHERE item_id = ?1 AND agent = ?3
        \\  UNION ALL SELECT created_at FROM items WHERE id = ?1 AND author_kind = ?2 AND author = ?3
        \\  UNION ALL SELECT created_at FROM comments WHERE item_id = ?1 AND author_kind = ?2 AND author = ?3
        \\  UNION ALL SELECT created_at FROM events WHERE item_id = ?1 AND author_kind = ?2 AND author = ?3
        \\)
    , .{ id, by.author.kind, by.author.name });
    return if (row) |found| found.at else null;
}

/// Notes that the agent looks at the item now. A waiting request is seen by that.
pub fn record(db: *Db, arena: Allocator, id: u32, by: By) !void {
    try db.run(
        \\INSERT INTO visits (item_id, agent, visited_at) VALUES (?, ?, ?)
        \\ON CONFLICT (item_id, agent) DO UPDATE SET visited_at = excluded.visited_at
    , .{ id, by.author.name, by.at });
    if (try items.findRequest(db, arena, id) != null) try items.addEvent(db, id, .{ .kind = .seen }, by);
}
