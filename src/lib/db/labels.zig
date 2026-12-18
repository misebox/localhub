//! Labels: names the user gives to group issues, each with one of 16 colors.

const std = @import("std");
const db_mod = @import("../db.zig");
const items = @import("items.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;

pub const max_count = 100;
/// In code points.
pub const max_name = 16;

/// Hues 22.5 degrees apart, in order around the color wheel.
pub const Color = enum { red, orange, amber, yellow, lime, green, emerald, teal, cyan, sky, blue, indigo, violet, purple, magenta, rose };

pub const names_of_colors = "red, orange, amber, yellow, lime, green, emerald, teal, cyan, sky, blue, indigo, violet, purple, magenta, rose";

pub const Label = struct { id: u32, name: []const u8, color: Color };

pub const Entry = struct { id: u32, name: []const u8, color: Color, issue_count: u32 };

/// A label of an issue, for lists of issues.
pub const IssueLabel = struct { issue_id: u32, name: []const u8, color: Color };

pub fn parseColor(db: *Db, name: []const u8) !Color {
    return std.meta.stringToEnum(Color, name) orelse
        db.refuse(error.InvalidRequest, "there is no color {s} (colors: " ++ names_of_colors ++ ")", .{name});
}

/// The name without the spaces around it. Refuses an empty or a long one, and
/// control characters.
pub fn cleanName(db: *Db, raw: []const u8) ![]const u8 {
    const name = trimSpaces(raw);
    if (name.len == 0) return db.refuse(error.InvalidRequest, "a label needs a name", .{});
    const count = std.unicode.utf8CountCodepoints(name) catch
        return db.refuse(error.InvalidRequest, "a label name must be UTF-8", .{});
    if (count > max_name) return db.refuse(error.InvalidRequest, "a label name has {d} characters at most: {s}", .{ max_name, name });
    for (name) |byte| {
        if (byte < 0x20 or byte == 0x7f) return db.refuse(error.InvalidRequest, "a label name cannot have control characters", .{});
    }
    return name;
}

/// Without spaces at both ends, the ideographic space (U+3000) included.
fn trimSpaces(text: []const u8) []const u8 {
    const ideographic_space = "\u{3000}";
    var rest = text;
    while (true) {
        const before = rest.len;
        rest = std.mem.trim(u8, rest, " \t");
        while (std.mem.startsWith(u8, rest, ideographic_space)) rest = rest[ideographic_space.len..];
        while (std.mem.endsWith(u8, rest, ideographic_space)) rest = rest[0 .. rest.len - ideographic_space.len];
        if (rest.len == before) return rest;
    }
}

/// By its name, in any case of its ASCII letters.
pub fn find(db: *Db, arena: Allocator, name: []const u8) !?Label {
    return db.first(arena, Label, "SELECT id, name, color FROM labels WHERE name = ?", .{try cleanName(db, name)});
}

pub fn get(db: *Db, arena: Allocator, name: []const u8) !Label {
    return try find(db, arena, name) orelse db.refuse(error.NotFound, "there is no label {s}", .{trimSpaces(name)});
}

/// In the order of their names, with the number of issues of each.
pub fn list(db: *Db, arena: Allocator) ![]Entry {
    return db.all(arena, Entry,
        \\SELECT l.id, l.name, l.color,
        \\  (SELECT count(*) FROM issue_labels il JOIN items i ON i.id = il.issue_id WHERE il.label_id = l.id AND i.is_deleted = 0)
        \\FROM labels l ORDER BY l.name COLLATE NOCASE
    , .{});
}

/// Makes a label with the color that the fewest labels have.
pub fn create(db: *Db, arena: Allocator, name: []const u8, by: By) !Label {
    const clean = try cleanName(db, name);
    if (try find(db, arena, clean)) |old| return db.refuse(error.InvalidRequest, "there is a label {s} already", .{old.name});
    const Count = struct { count: u32 };
    const count = (try db.first(arena, Count, "SELECT count(*) FROM labels", .{})) orelse Count{ .count = 0 };
    if (count.count >= max_count) return db.refuse(error.InvalidRequest, "a project can have {d} labels at most", .{max_count});
    const color = leastUsed(try db.all(arena, ColorRow, "SELECT color FROM labels", .{}));
    try db.run("INSERT INTO labels (name, color, created_at) VALUES (?, ?, ?)", .{ clean, color, by.at });
    return .{ .id = try db.lastId(), .name = clean, .color = color };
}

const ColorRow = struct { color: Color };

const color_count = std.enums.values(Color).len;

/// The order new labels take the colors in: 7 steps round the wheel each time,
/// so that the first labels of a project get hues far apart.
const pick_order = blk: {
    var order: [color_count]Color = undefined;
    for (&order, 0..) |*color, i| color.* = @fromBackingInt(@intCast(i * 7 % color_count));
    break :blk order;
};

/// The color that the fewest of `used` have; the first in `pick_order` on a tie.
fn leastUsed(used: []const ColorRow) Color {
    var counts: [color_count]u32 = @splat(0);
    for (used) |row| counts[@backingInt(row.color)] += 1;
    var best = pick_order[0];
    for (pick_order) |color| {
        if (counts[@backingInt(color)] < counts[@backingInt(best)]) best = color;
    }
    return best;
}

pub fn rename(db: *Db, arena: Allocator, name: []const u8, new_name: []const u8) !Label {
    const label = try get(db, arena, name);
    const clean = try cleanName(db, new_name);
    if (try find(db, arena, clean)) |other| {
        if (other.id != label.id) return db.refuse(error.InvalidRequest, "there is a label {s} already", .{other.name});
    }
    try db.run("UPDATE labels SET name = ? WHERE id = ?", .{ clean, label.id });
    return .{ .id = label.id, .name = clean, .color = label.color };
}

pub fn setColor(db: *Db, arena: Allocator, name: []const u8, color: Color) !Label {
    const label = try get(db, arena, name);
    try db.run("UPDATE labels SET color = ? WHERE id = ?", .{ color, label.id });
    return .{ .id = label.id, .name = label.name, .color = color };
}

/// Takes it off every issue too.
pub fn delete(db: *Db, arena: Allocator, name: []const u8) !void {
    const label = try get(db, arena, name);
    try db.run("DELETE FROM labels WHERE id = ?", .{label.id});
}

/// The labels of an issue, in the order of their names.
pub fn ofIssue(db: *Db, arena: Allocator, issue_id: u32) ![]Label {
    return db.all(arena, Label,
        \\SELECT l.id, l.name, l.color FROM labels l JOIN issue_labels il ON il.label_id = l.id
        \\WHERE il.issue_id = ? ORDER BY l.name COLLATE NOCASE
    , .{issue_id});
}

/// The labels of all issues, by issue, then in the order of their names.
pub fn ofIssues(db: *Db, arena: Allocator) ![]IssueLabel {
    return db.all(arena, IssueLabel,
        \\SELECT il.issue_id, l.name, l.color FROM labels l JOIN issue_labels il ON il.label_id = l.id
        \\ORDER BY il.issue_id, l.name COLLATE NOCASE
    , .{});
}

/// Adds labels to an issue; a name that no label has makes a new one. Returns the
/// labels it added.
pub fn add(db: *Db, arena: Allocator, issue_id: u32, names: []const []const u8, by: By) ![]Label {
    _ = try items.getLiveOf(db, arena, issue_id, .issue);
    var added: std.ArrayList(Label) = .empty;
    for (names) |name| {
        const label = try find(db, arena, name) orelse try create(db, arena, name, by);
        if (try has(db, arena, issue_id, label.id)) continue;
        try db.run("INSERT INTO issue_labels (issue_id, label_id) VALUES (?, ?)", .{ issue_id, label.id });
        try items.addEvent(db, issue_id, .{ .kind = .labeled, .detail = label.name }, by);
        try added.append(arena, label);
    }
    if (added.items.len > 0) try items.touch(db, issue_id, by);
    return added.items;
}

/// Takes labels off an issue. Returns the labels it took off.
pub fn remove(db: *Db, arena: Allocator, issue_id: u32, names: []const []const u8, by: By) ![]Label {
    _ = try items.getLiveOf(db, arena, issue_id, .issue);
    var removed: std.ArrayList(Label) = .empty;
    for (names) |name| {
        const label = try get(db, arena, name);
        if (!try has(db, arena, issue_id, label.id)) continue;
        try db.run("DELETE FROM issue_labels WHERE issue_id = ? AND label_id = ?", .{ issue_id, label.id });
        try items.addEvent(db, issue_id, .{ .kind = .unlabeled, .detail = label.name }, by);
        try removed.append(arena, label);
    }
    if (removed.items.len > 0) try items.touch(db, issue_id, by);
    return removed.items;
}

/// Makes `names` the labels of an issue.
pub fn set(db: *Db, arena: Allocator, issue_id: u32, names: []const []const u8, by: By) !void {
    var gone: std.ArrayList([]const u8) = .empty;
    for (try ofIssue(db, arena, issue_id)) |label| {
        for (names) |name| {
            if (std.ascii.eqlIgnoreCase(trimSpaces(name), label.name)) break;
        } else try gone.append(arena, label.name);
    }
    _ = try remove(db, arena, issue_id, gone.items, by);
    _ = try add(db, arena, issue_id, names, by);
}

fn has(db: *Db, arena: Allocator, issue_id: u32, label_id: u32) !bool {
    const Row = struct { id: u32 };
    return try db.first(arena, Row, "SELECT id FROM issue_labels WHERE issue_id = ? AND label_id = ?", .{ issue_id, label_id }) != null;
}

const testing = std.testing;

test trimSpaces {
    try testing.expectEqualStrings("a b", trimSpaces("  a b\t"));
    try testing.expectEqualStrings("設計", trimSpaces("\u{3000} 設計\u{3000}"));
    try testing.expectEqualStrings("", trimSpaces(" \u{3000} "));
}

test leastUsed {
    try testing.expectEqual(Color.red, leastUsed(&.{}));
    try testing.expectEqual(Color.teal, leastUsed(&.{.{ .color = .red }}));
    try testing.expectEqual(Color.magenta, leastUsed(&.{ .{ .color = .red }, .{ .color = .teal } }));
    // A color used less wins over the order.
    try testing.expectEqual(Color.red, leastUsed(&.{ .{ .color = .teal }, .{ .color = .magenta } }));
}

test pick_order {
    var seen: [color_count]bool = @splat(false);
    for (pick_order) |color| seen[@backingInt(color)] = true;
    try testing.expect(std.mem.allEqual(bool, &seen, true));
}
