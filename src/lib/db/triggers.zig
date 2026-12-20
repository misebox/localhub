//! Triggers: the commands that run in order when an event of a proposal matches
//! the patterns of a branch and of the changed files.

const std = @import("std");
const commands = @import("commands.zig");
const db_mod = @import("../db.zig");
const glob = @import("../glob.zig");
const jobs = @import("jobs.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;
const Command = commands.Command;

pub const max_count = 16;

/// In the order of the table of events in the design.
pub const Event = enum {
    /// A proposal was made, or its branch has new commits.
    proposal,
    /// The newest commit of a proposal was approved.
    approved,
    merged,
    /// A proposal was closed without a merge.
    closed,
};

pub const Trigger = struct {
    id: u32,
    name: []const u8,
    is_required: bool,
    created_at: []const u8,
    updated_at: []const u8,
};

pub const PatternKind = enum { branch, path };

/// What a new trigger has, or what an edit changes: null keeps it.
pub const Fields = struct {
    name: ?[]const u8 = null,
    events: ?[]const Event = null,
    branches: ?[]const []const u8 = null,
    paths: ?[]const []const u8 = null,
    command_ids: ?[]const u32 = null,
};

const columns = "id, name, is_required, created_at, updated_at";

pub fn create(db: *Db, arena: Allocator, fields: Fields, by: By) !u32 {
    const Count = struct { count: u32 };
    const count = (try db.first(arena, Count, "SELECT count(*) FROM triggers", .{})) orelse Count{ .count = 0 };
    if (count.count >= max_count) return db.refuse(error.InvalidRequest, "a project can have {d} triggers at most", .{max_count});
    const name = fields.name orelse return db.refuse(error.InvalidRequest, "a trigger needs a name", .{});
    if (fields.events == null) return db.refuse(error.InvalidRequest, "a trigger needs an event", .{});
    if (fields.command_ids == null) return db.refuse(error.InvalidRequest, "a trigger needs a command", .{});
    try checkFields(db, arena, fields, null);
    try db.run("INSERT INTO triggers (name, created_at, updated_at) VALUES (?, ?2, ?2)", .{ name, by.at });
    const id = try db.lastId();
    try setLists(db, id, fields);
    return id;
}

/// Changes what `fields` has. A trigger whose events no more have `proposal` is
/// not required.
pub fn edit(db: *Db, arena: Allocator, id: u32, fields: Fields, by: By) !void {
    const old = try getById(db, arena, id);
    try checkFields(db, arena, fields, id);
    const is_required = old.is_required and if (fields.events) |events| hasProposal(events) else true;
    try db.run(
        "UPDATE triggers SET name = ?, is_required = ?, updated_at = ? WHERE id = ?",
        .{ fields.name orelse old.name, is_required, by.at, id },
    );
    try setLists(db, id, fields);
}

/// Makes `ids` the triggers required to merge, and no others. Each needs
/// `proposal` among its events.
pub fn setRequired(db: *Db, arena: Allocator, ids: []const u32) !void {
    for (ids) |id| {
        const trigger = try getById(db, arena, id);
        if (!hasProposal(try listEvents(db, arena, id))) {
            return db.refuse(error.InvalidRequest, "{s} is not on proposal: only a trigger on proposal can be required", .{trigger.name});
        }
    }
    try db.run("UPDATE triggers SET is_required = 0 WHERE is_required = 1", .{});
    for (ids) |id| try db.run("UPDATE triggers SET is_required = 1 WHERE id = ?", .{id});
}

/// The names of the triggers required to merge, in the order they were made.
pub fn listRequiredNames(db: *Db, arena: Allocator) ![]const []const u8 {
    const Row = struct { name: []const u8 };
    const rows = try db.all(arena, Row, "SELECT name FROM triggers WHERE is_required = 1 ORDER BY id", .{});
    const names = try arena.alloc([]const u8, rows.len);
    for (rows, names) |row, *name| name.* = row.name;
    return names;
}

fn hasProposal(events: []const Event) bool {
    return std.mem.findScalar(Event, events, .proposal) != null;
}

/// Its events, in the order of `Event`.
pub fn listEvents(db: *Db, arena: Allocator, id: u32) ![]const Event {
    const Row = struct { event: Event };
    const rows = try db.all(arena, Row, "SELECT event FROM trigger_events WHERE trigger_id = ?", .{id});
    var events: std.ArrayList(Event) = .empty;
    for (std.enums.values(Event)) |event| {
        for (rows) |row| if (row.event == event) try events.append(arena, event);
    }
    return events.items;
}

/// Its running jobs go on; those that wait for one are cancelled.
pub fn delete(db: *Db, arena: Allocator, id: u32, at: []const u8) !void {
    _ = try getById(db, arena, id);
    try db.run("UPDATE jobs SET state = 'cancelled', finished_at = ? WHERE trigger_id = ? AND state = 'waiting'", .{ at, id });
    try jobs.endLeftRuns(db);
    try db.run("DELETE FROM triggers WHERE id = ?", .{id});
}

/// By its name, in any case.
pub fn find(db: *Db, arena: Allocator, name: []const u8) !?Trigger {
    return db.first(arena, Trigger, "SELECT " ++ columns ++ " FROM triggers WHERE name = ?", .{name});
}

pub fn get(db: *Db, arena: Allocator, name: []const u8) !Trigger {
    return try find(db, arena, name) orelse db.refuse(error.NotFound, "there is no trigger {s}", .{name});
}

pub fn getById(db: *Db, arena: Allocator, id: u32) !Trigger {
    const found = try db.first(arena, Trigger, "SELECT " ++ columns ++ " FROM triggers WHERE id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no trigger {d}", .{id});
}

/// In the order they were made.
pub fn list(db: *Db, arena: Allocator) ![]Trigger {
    return db.all(arena, Trigger, "SELECT " ++ columns ++ " FROM triggers ORDER BY id", .{});
}

pub fn listOf(db: *Db, arena: Allocator, event: Event) ![]Trigger {
    return db.all(arena, Trigger, "SELECT " ++ columns ++ " FROM triggers t WHERE EXISTS " ++
        "(SELECT 1 FROM trigger_events e WHERE e.trigger_id = t.id AND e.event = ?) ORDER BY id", .{event});
}

pub fn listPatterns(db: *Db, arena: Allocator, id: u32, kind: PatternKind) ![]const []const u8 {
    const Row = struct { pattern: []const u8 };
    const rows = try db.all(arena, Row, "SELECT pattern FROM trigger_patterns WHERE trigger_id = ? AND kind = ? ORDER BY position", .{ id, kind });
    const patterns = try arena.alloc([]const u8, rows.len);
    for (rows, patterns) |row, *pattern| pattern.* = row.pattern;
    return patterns;
}

/// Its commands, in the order they run.
pub fn listCommands(db: *Db, arena: Allocator, id: u32) ![]Command {
    return db.all(arena, Command, "SELECT " ++ commands.columns ++ " " ++
        "FROM trigger_commands t JOIN commands c ON c.id = t.command_id WHERE t.trigger_id = ? ORDER BY t.position", .{id});
}

/// The names of the triggers that run a command.
pub fn listNamesWith(db: *Db, arena: Allocator, command_id: u32) ![]const []const u8 {
    const Row = struct { name: []const u8 };
    const rows = try db.all(arena, Row, "SELECT t.name FROM triggers t JOIN trigger_commands c ON c.trigger_id = t.id WHERE c.command_id = ? ORDER BY t.id", .{command_id});
    const names = try arena.alloc([]const u8, rows.len);
    for (rows, names) |row, *name| name.* = row.name;
    return names;
}

fn setLists(db: *Db, id: u32, fields: Fields) !void {
    if (fields.events) |events| {
        try db.run("DELETE FROM trigger_events WHERE trigger_id = ?", .{id});
        for (events) |event| try db.run("INSERT OR IGNORE INTO trigger_events (trigger_id, event) VALUES (?, ?)", .{ id, event });
    }
    if (fields.branches) |patterns| try setPatterns(db, id, .branch, patterns);
    if (fields.paths) |patterns| try setPatterns(db, id, .path, patterns);
    if (fields.command_ids) |ids| {
        try db.run("DELETE FROM trigger_commands WHERE trigger_id = ?", .{id});
        for (ids, 0..) |command_id, position| {
            try db.run("INSERT INTO trigger_commands (trigger_id, position, command_id) VALUES (?, ?, ?)", .{ id, position, command_id });
        }
    }
}

fn setPatterns(db: *Db, id: u32, kind: PatternKind, patterns: []const []const u8) !void {
    try db.run("DELETE FROM trigger_patterns WHERE trigger_id = ? AND kind = ?", .{ id, kind });
    for (patterns, 0..) |pattern, position| {
        try db.run("INSERT INTO trigger_patterns (trigger_id, kind, position, pattern) VALUES (?, ?, ?, ?)", .{ id, kind, position, pattern });
    }
}

fn checkFields(db: *Db, arena: Allocator, fields: Fields, own_id: ?u32) !void {
    if (fields.name) |name| {
        if (commands.problemOfBareName(name)) |problem| return db.refuse(error.InvalidRequest, "{s}", .{problem});
        if (try find(db, arena, name)) |other| if (other.id != own_id) {
            return db.refuse(error.InvalidRequest, "there is a trigger {s} already", .{other.name});
        };
    }
    if (fields.events) |events| if (events.len == 0) return db.refuse(error.InvalidRequest, "a trigger needs an event", .{});
    if (fields.branches) |patterns| if (glob.problemOfList(patterns)) |problem| {
        return db.refuse(error.InvalidRequest, "branches: {s}", .{problem});
    };
    if (fields.paths) |patterns| if (glob.problemOfList(patterns)) |problem| {
        return db.refuse(error.InvalidRequest, "paths: {s}", .{problem});
    };
    if (fields.command_ids) |ids| {
        if (ids.len == 0) return db.refuse(error.InvalidRequest, "a trigger needs a command", .{});
        for (ids, 0..) |id, i| {
            const command = try commands.getById(db, arena, id);
            if (std.mem.findScalar(u32, ids[0..i], id) != null) {
                return db.refuse(error.InvalidRequest, "{s} is in the commands twice", .{command.name});
            }
        }
    }
}

/// Where the newest job on `proposal` of each required trigger stands, among
/// those that match. Refuses to merge unless all succeeded at `head`.
pub fn checkPassed(db: *Db, arena: Allocator, proposal_id: u32, head: []const u8, required: []const Trigger) !void {
    const Job = struct { state: []const u8, commit_hash: ?[]const u8 };
    for (required) |trigger| {
        const found = try db.first(arena, Job, "SELECT state, commit_hash FROM jobs WHERE proposal_id = ? AND trigger_id = ? AND event = 'proposal' ORDER BY id DESC LIMIT 1", .{ proposal_id, trigger.id });
        const why: []const u8 = if (found) |job| blk: {
            if (!std.mem.eql(u8, job.commit_hash orelse "", head)) break :blk "not run at the newest commit";
            if (std.mem.eql(u8, job.state, "succeeded")) continue;
            break :blk job.state;
        } else "not run";
        return db.refuse(error.CheckNotPassed, "#{d}: the trigger {s} is required and is {s}", .{ proposal_id, trigger.name, why });
    }
}

// ---- Branch heads ----

pub const Head = struct { name: []const u8, commit: []const u8 };

/// The heads of the branches when `lh serve` last looked.
pub fn listHeads(db: *Db, arena: Allocator) ![]Head {
    return db.all(arena, Head, "SELECT name, commit_hash FROM branch_heads ORDER BY name", .{});
}

pub fn setHead(db: *Db, name: []const u8, commit: []const u8) !void {
    try db.run("INSERT INTO branch_heads (name, commit_hash) VALUES (?1, ?2) ON CONFLICT (name) DO UPDATE SET commit_hash = ?2", .{ name, commit });
}

pub fn deleteHead(db: *Db, name: []const u8) !void {
    try db.run("DELETE FROM branch_heads WHERE name = ?", .{name});
}
