//! The database of a repository, `.localhub/lh.db`. All SQL is in this file.

const std = @import("std");
const sqbyte = @import("sqbyte");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const Value = sqbyte.Value;

pub const db_path = paths.localhub_dir ++ "/lh.db";

const schema = @embedFile("schema.sql");
const schema_version = 1;
const busy_timeout = "PRAGMA busy_timeout = 5000";

pub const Error = sqbyte.Error || error{
    /// A newer lh wrote the database.
    NewerDatabase,
    /// A value does not fit the type it is read as.
    UnexpectedValue,
};

pub const Db = struct {
    handle: *sqbyte.Database,

    /// Opens the database, creating it if missing. `:memory:` keeps it in memory.
    pub fn open(gpa: Allocator, path: []const u8) Error!Db {
        const db: Db = .{ .handle = try .open(gpa, path, .{}) };
        errdefer db.close();
        try db.handle.exec(busy_timeout);
        if (try db.version() == 0) try db.create();
        if (try db.version() > schema_version) return error.NewerDatabase;
        return db;
    }

    pub fn close(db: Db) void {
        db.handle.close();
    }

    /// What went wrong in the last call that failed with `err`.
    pub fn errorMessage(db: Db, err: sqbyte.Error) []const u8 {
        return db.handle.errorMessage(err);
    }

    pub fn begin(db: Db) Error!void {
        try db.handle.exec("BEGIN IMMEDIATE");
    }

    pub fn commit(db: Db) Error!void {
        try db.handle.exec("COMMIT");
    }

    /// For `errdefer`: does nothing if the transaction is over already.
    pub fn rollback(db: Db) void {
        db.handle.rollback() catch {};
    }

    fn create(db: Db) Error!void {
        try db.begin();
        errdefer db.rollback();
        // Another process may have created it while this one waited.
        if (try db.version() == 0) {
            try db.handle.exec(schema);
            try db.handle.exec(std.fmt.comptimePrint("PRAGMA user_version = {d}", .{schema_version}));
        }
        try db.commit();
    }

    fn version(db: Db) Error!i64 {
        const statement = try db.prepare("PRAGMA user_version", .{});
        defer statement.deinit();
        return if (try statement.step()) readValue(i64, statement.column(0)) else 0;
    }

    /// Runs one statement and ignores its rows. `args` is a tuple for the `?`s.
    fn run(db: Db, sql: []const u8, args: anytype) Error!void {
        const statement = try db.prepare(sql, args);
        defer statement.deinit();
        while (try statement.step()) {}
    }

    /// The rows as `T`s, whose fields are the columns in order. `arena` owns the text.
    fn all(db: Db, arena: Allocator, comptime T: type, sql: []const u8, args: anytype) Error![]T {
        const statement = try db.prepare(sql, args);
        defer statement.deinit();
        var rows: std.ArrayList(T) = .empty;
        while (try statement.step()) try rows.append(arena, try readRow(arena, T, statement));
        return rows.items;
    }

    /// The first row, or null if there is none.
    fn first(db: Db, arena: Allocator, comptime T: type, sql: []const u8, args: anytype) Error!?T {
        const statement = try db.prepare(sql, args);
        defer statement.deinit();
        return if (try statement.step()) try readRow(arena, T, statement) else null;
    }

    fn prepare(db: Db, sql: []const u8, args: anytype) Error!*sqbyte.Statement {
        const statement = try db.handle.prepare(sql);
        errdefer statement.deinit();
        std.debug.assert(statement.parameterCount() == args.len);
        inline for (args, 1..) |arg, i| try statement.bindValue(i, toValue(arg));
        return statement;
    }
};

fn toValue(arg: anytype) Value {
    return switch (@typeInfo(@TypeOf(arg))) {
        .null => .null,
        .optional => if (arg) |some| toValue(some) else .null,
        .bool => .fromBool(arg),
        .int, .comptime_int => .{ .int = @intCast(arg) },
        .@"enum", .enum_literal => .{ .text = @tagName(arg) },
        else => .{ .text = arg },
    };
}

fn readRow(arena: Allocator, comptime T: type, statement: *const sqbyte.Statement) Error!T {
    const fields = @typeInfo(T).@"struct".field_names;
    std.debug.assert(statement.columnCount() == fields.len);
    var row: T = undefined;
    inline for (fields, 0..) |name, i| {
        const read = try readValue(@FieldType(T, name), statement.column(i));
        @field(row, name) = switch (@FieldType(T, name)) {
            []const u8 => try arena.dupe(u8, read),
            ?[]const u8 => if (read) |text| try arena.dupe(u8, text) else null,
            else => read,
        };
    }
    return row;
}

fn readValue(comptime T: type, value: Value) error{UnexpectedValue}!T {
    switch (@typeInfo(T)) {
        .optional => |optional| return if (value == .null) null else try readValue(optional.child, value),
        .bool => return value == .int and value.int != 0,
        .int => if (value == .int) return std.math.cast(T, value.int) orelse error.UnexpectedValue,
        .@"enum" => if (value == .text) return std.meta.stringToEnum(T, value.text) orelse error.UnexpectedValue,
        else => if (value == .text) return value.text,
    }
    return error.UnexpectedValue;
}

const testing = std.testing;

const insert_item =
    "INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES (?, ?, 'human', 'user', ?3, ?3)";
const test_time = "2026-01-31T09:15:00Z";

test "rows are read as a struct" {
    const db: Db = try .open(testing.allocator, ":memory:");
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Item = struct { id: u32, kind: enum { issue, proposal }, title: []const u8, is_deleted: bool, deleted_by: ?[]const u8 };
    const select = "SELECT id, kind, title, is_deleted, NULL FROM items WHERE id = ?";

    try db.run(insert_item, .{ .proposal, "ログイン", test_time });
    const item = (try db.first(arena.allocator(), Item, select, .{1})).?;
    try testing.expectEqual(1, item.id);
    try testing.expectEqual(.proposal, item.kind);
    try testing.expectEqualStrings("ログイン", item.title);
    try testing.expect(!item.is_deleted);
    try testing.expectEqual(null, item.deleted_by);
    try testing.expectEqual(null, try db.first(arena.allocator(), Item, select, .{2}));
    try testing.expectEqual(1, (try db.all(arena.allocator(), Item, select, .{1})).len);
}

test "a value of another type is an error" {
    const db: Db = try .open(testing.allocator, ":memory:");
    defer db.close();
    const Row = struct { value: u8 };
    for ([_][]const u8{ "SELECT 'text'", "SELECT NULL", "SELECT 256" }) |sql| {
        try testing.expectError(error.UnexpectedValue, db.first(testing.allocator, Row, sql, .{}));
    }
}

test "the schema refuses rows that break its rules" {
    const db: Db = try .open(testing.allocator, ":memory:");
    defer db.close();
    try testing.expectError(error.Constraint, db.run(insert_item, .{ .issue, "", test_time }));
    const insert_event =
        "INSERT INTO events (item_id, kind, author_kind, author, created_at) VALUES (?, 'closed', 'human', 'user', ?)";
    try testing.expectError(error.Constraint, db.run(insert_event, .{ 99, test_time }));
}

test "a database is kept, a rolled back change is not, and a newer one is refused" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    const Count = struct { items: u32 };
    {
        const db: Db = try .open(testing.allocator, path);
        defer db.close();
        try db.run(insert_item, .{ .issue, "Kept", test_time });
        try db.begin();
        try db.run(insert_item, .{ .issue, "Lost", test_time });
        db.rollback();
    }
    {
        const db: Db = try .open(testing.allocator, path);
        defer db.close();
        const count = (try db.first(testing.allocator, Count, "SELECT count(*) FROM items", .{})).?;
        try testing.expectEqual(1, count.items);
        try db.run("PRAGMA user_version = 2", .{});
    }
    try testing.expectError(error.NewerDatabase, Db.open(testing.allocator, path));
}
