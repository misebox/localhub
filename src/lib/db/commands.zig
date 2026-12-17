//! Commands: a name for one line of shell, with its directory and environment, and
//! the lists of commands that Proposal Check and After Merge run.

const std = @import("std");
const db_mod = @import("../db.zig");

const Allocator = std.mem.Allocator;
const By = db_mod.By;
const Db = db_mod.Db;

pub const max_count = 16;
pub const max_name = 64;
/// Words that `lh run` takes as its subcommands.
const reserved_names = [_][]const u8{ "list", "show", "cancel" };

pub const Command = struct {
    id: u32,
    name: []const u8,
    line: []const u8,
    /// From the root of the worktree; "" is the root.
    dir: []const u8,
    is_shortcut: bool,
    created_at: []const u8,
    updated_at: []const u8,
};

pub const EnvVar = struct { name: []const u8, value: []const u8 };

/// What a new command has, or what an edit changes: null keeps it.
pub const Fields = struct {
    name: ?[]const u8 = null,
    line: ?[]const u8 = null,
    dir: ?[]const u8 = null,
    env_files: ?[]const []const u8 = null,
    env: ?[]const EnvVar = null,
    is_shortcut: ?bool = null,
};

pub const Trigger = enum {
    proposal_check,
    after_merge,

    fn table(trigger: Trigger) []const u8 {
        return switch (trigger) {
            .proposal_check => "proposal_check_commands",
            .after_merge => "after_merge_commands",
        };
    }

    /// As in messages: "Proposal Check".
    pub fn label(trigger: Trigger) []const u8 {
        return switch (trigger) {
            .proposal_check => "Proposal Check",
            .after_merge => "After Merge",
        };
    }
};

const columns = "id, name, line, dir, is_shortcut, created_at, updated_at";

pub fn create(db: *Db, arena: Allocator, fields: Fields, by: By) !u32 {
    const Count = struct { count: u32 };
    const count = (try db.first(arena, Count, "SELECT count(*) FROM commands", .{})) orelse Count{ .count = 0 };
    if (count.count >= max_count) return db.refuse(error.InvalidRequest, "a project can have {d} commands at most", .{max_count});
    const name = fields.name orelse return db.refuse(error.InvalidRequest, "a command needs a name", .{});
    const line = fields.line orelse return db.refuse(error.InvalidRequest, "a command needs a line to run", .{});
    try checkFields(db, arena, fields, null);
    try db.run(
        "INSERT INTO commands (name, line, dir, is_shortcut, created_at, updated_at) VALUES (?, ?, ?, ?, ?5, ?5)",
        .{ name, line, fields.dir orelse "", fields.is_shortcut orelse false, by.at },
    );
    const id = try db.lastId();
    try setEnv(db, id, fields);
    return id;
}

/// Changes what `fields` has. Returns the command as it was.
pub fn edit(db: *Db, arena: Allocator, id: u32, fields: Fields, by: By) !Command {
    const old = try getById(db, arena, id);
    try checkFields(db, arena, fields, id);
    try db.run(
        "UPDATE commands SET name = ?, line = ?, dir = ?, is_shortcut = ?, updated_at = ? WHERE id = ?",
        .{ fields.name orelse old.name, fields.line orelse old.line, fields.dir orelse old.dir, fields.is_shortcut orelse old.is_shortcut, by.at, id },
    );
    try setEnv(db, id, fields);
    return old;
}

/// Refuses while Proposal Check or After Merge has it, or while it runs. Its runs go
/// with it, but not those of the triggers, which keep its name.
pub fn delete(db: *Db, arena: Allocator, id: u32) !void {
    const command = try getById(db, arena, id);
    for (std.enums.values(Trigger)) |trigger| {
        if (try isInTrigger(db, arena, trigger, id)) {
            return db.refuse(error.CommandInUse, "{s} runs {s}: take it out of {s} first", .{ trigger.label(), command.name, trigger.label() });
        }
    }
    if (try isRunning(db, arena, id)) return db.refuse(error.CommandInUse, "{s} is running: wait or cancel it first", .{command.name});
    try db.run("DELETE FROM commands WHERE id = ?", .{id});
}

/// By its name, in any case.
pub fn find(db: *Db, arena: Allocator, name: []const u8) !?Command {
    return db.first(arena, Command, "SELECT " ++ columns ++ " FROM commands WHERE name = ?", .{name});
}

pub fn get(db: *Db, arena: Allocator, name: []const u8) !Command {
    return try find(db, arena, name) orelse db.refuse(error.NotFound, "there is no command {s}", .{name});
}

pub fn getById(db: *Db, arena: Allocator, id: u32) !Command {
    const found = try db.first(arena, Command, "SELECT " ++ columns ++ " FROM commands WHERE id = ?", .{id});
    return found orelse db.refuse(error.NotFound, "there is no command {d}", .{id});
}

/// In the order of their names.
pub fn list(db: *Db, arena: Allocator) ![]Command {
    return db.all(arena, Command, "SELECT " ++ columns ++ " FROM commands ORDER BY name COLLATE NOCASE", .{});
}

pub fn listEnvFiles(db: *Db, arena: Allocator, id: u32) ![]const []const u8 {
    const Row = struct { path: []const u8 };
    const rows = try db.all(arena, Row, "SELECT path FROM command_env_files WHERE command_id = ? ORDER BY position", .{id});
    const paths = try arena.alloc([]const u8, rows.len);
    for (rows, paths) |row, *path| path.* = row.path;
    return paths;
}

pub fn listEnv(db: *Db, arena: Allocator, id: u32) ![]EnvVar {
    return db.all(arena, EnvVar, "SELECT name, value FROM command_env_vars WHERE command_id = ? ORDER BY position", .{id});
}

fn setEnv(db: *Db, id: u32, fields: Fields) !void {
    if (fields.env_files) |paths| {
        try db.run("DELETE FROM command_env_files WHERE command_id = ?", .{id});
        for (paths, 0..) |path, position| {
            try db.run("INSERT INTO command_env_files (command_id, position, path) VALUES (?, ?, ?)", .{ id, position, path });
        }
    }
    if (fields.env) |vars| {
        try db.run("DELETE FROM command_env_vars WHERE command_id = ?", .{id});
        for (vars, 0..) |variable, position| {
            try db.run("INSERT INTO command_env_vars (command_id, position, name, value) VALUES (?, ?, ?, ?)", .{ id, position, variable.name, variable.value });
        }
    }
}

fn checkFields(db: *Db, arena: Allocator, fields: Fields, own_id: ?u32) !void {
    if (fields.name) |name| {
        if (problemOfName(name)) |problem| return db.refuse(error.InvalidRequest, "{s}", .{problem});
        if (try find(db, arena, name)) |other| if (other.id != own_id) {
            return db.refuse(error.InvalidRequest, "there is a command {s} already", .{other.name});
        };
    }
    if (fields.line) |line| {
        if (std.mem.trim(u8, line, " \t").len == 0) return db.refuse(error.InvalidRequest, "the command is empty", .{});
        if (std.mem.findAny(u8, line, "\r\n\x00") != null) return db.refuse(error.InvalidRequest, "a command is one line", .{});
    }
    if (fields.dir) |dir| if (dir.len > 0) {
        if (problemOfPath(dir)) |problem| return db.refuse(error.InvalidRequest, "the directory {s}", .{problem});
    };
    if (fields.env_files) |paths| for (paths) |path| {
        if (path.len == 0) return db.refuse(error.InvalidRequest, "an env file needs a path", .{});
        if (problemOfPath(path)) |problem| return db.refuse(error.InvalidRequest, "the env file {s}", .{problem});
    };
    if (fields.env) |vars| for (vars) |variable| {
        if (!isEnvName(variable.name)) return db.refuse(error.InvalidRequest, "{s} is not a name of an environment variable", .{variable.name});
        if (std.mem.findScalar(u8, variable.value, 0) != null) return db.refuse(error.InvalidRequest, "the value of {s} has a NUL", .{variable.name});
    };
}

/// Why `name` cannot name a command, or null.
pub fn problemOfName(name: []const u8) ?[]const u8 {
    if (name.len == 0) return "a command needs a name";
    if (name.len > max_name) return "a name has 64 characters at most";
    if (!std.ascii.isAlphanumeric(name[0])) return "a name starts with a letter or a digit";
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') return "a name has only letters, digits, _, . and -";
    }
    for (reserved_names) |word| {
        if (std.ascii.eqlIgnoreCase(name, word)) return "list, show and cancel are words of `lh run`";
    }
    return null;
}

/// Why a path inside a worktree or the repository is wrong, or null. Links are
/// checked where it runs.
pub fn problemOfPath(path: []const u8) ?[]const u8 {
    if (std.fs.path.isAbsolute(path) or path[0] == '~') return "is from the root, so it starts with no / or ~";
    if (std.mem.findScalar(u8, path, 0) != null) return "has a NUL";
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (std.mem.eql(u8, part, "..")) return "cannot go up with ..";
    }
    return null;
}

pub fn isEnvName(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return true;
}

// ---- Triggers ----

/// The commands of a trigger, in the order they run.
pub fn listTrigger(db: *Db, arena: Allocator, trigger: Trigger) ![]Command {
    return switch (trigger) {
        inline else => |known| db.all(arena, Command, "SELECT c.id, c.name, c.line, c.dir, c.is_shortcut, c.created_at, c.updated_at FROM " ++
            comptime known.table() ++ " t JOIN commands c ON c.id = t.command_id ORDER BY t.position", .{}),
    };
}

/// Replaces the commands of a trigger.
pub fn setTrigger(db: *Db, arena: Allocator, trigger: Trigger, ids: []const u32) !void {
    for (ids, 0..) |id, i| {
        _ = try getById(db, arena, id);
        if (std.mem.findScalar(u32, ids[0..i], id) != null) {
            return db.refuse(error.InvalidRequest, "{s} has a command twice", .{trigger.label()});
        }
    }
    switch (trigger) {
        inline else => |known| {
            const table = comptime known.table();
            try db.run("DELETE FROM " ++ table, .{});
            for (ids, 0..) |id, position| try db.run("INSERT INTO " ++ table ++ " (position, command_id) VALUES (?, ?)", .{ position, id });
        },
    }
}

fn isInTrigger(db: *Db, arena: Allocator, trigger: Trigger, id: u32) !bool {
    const Row = struct { one: u32 };
    return switch (trigger) {
        inline else => |known| try db.first(arena, Row, "SELECT 1 FROM " ++ comptime known.table() ++ " WHERE command_id = ?", .{id}) != null,
    };
}

pub fn isCheckRequired(db: *Db, arena: Allocator) !bool {
    const Row = struct { is_required: bool };
    const row = try db.first(arena, Row, "SELECT is_required FROM proposal_check_settings WHERE id = 1", .{});
    return if (row) |found| found.is_required else false;
}

pub fn setCheckRequired(db: *Db, is_required: bool) !void {
    try db.run("UPDATE proposal_check_settings SET is_required = ? WHERE id = 1", .{is_required});
}

fn isRunning(db: *Db, arena: Allocator, id: u32) !bool {
    const Row = struct { one: u32 };
    return try db.first(arena, Row,
        \\SELECT 1 FROM jobs WHERE command_id = ?1 AND state IN ('waiting', 'running')
        \\UNION ALL SELECT 1 FROM runs WHERE command_id = ?1 AND state = 'running'
    , .{id}) != null;
}

const testing = std.testing;

test problemOfName {
    for ([_][]const u8{ "test", "Lint.web", "a-b_c", "9" }) |name| try testing.expectEqual(null, problemOfName(name));
    const too_long: [max_name + 1]u8 = @splat('x');
    for ([_][]const u8{ "", ".", "..", "-x", "a b", "a/b", "List", &too_long }) |name| try testing.expect(problemOfName(name) != null);
}

test problemOfPath {
    for ([_][]const u8{ "web", "web/app", ".env", "./web" }) |path| try testing.expectEqual(null, problemOfPath(path));
    for ([_][]const u8{ "/etc", "~/x", "..", "web/../..", "a/../b" }) |path| try testing.expect(problemOfPath(path) != null);
}
