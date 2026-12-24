//! The database of a repository, `.localhub/lh.db`. All SQL is in this file and in `db/`.

const std = @import("std");
const builtin = @import("builtin");
const sqbyte = @import("sqbyte");
const paths = @import("paths.zig");

pub const items = @import("db/items.zig");
pub const attachments = @import("db/attachments.zig");
pub const comments = @import("db/comments.zig");
pub const import = @import("db/import.zig");
pub const issues = @import("db/issues.zig");
pub const proposals = @import("db/proposals.zig");
pub const visits = @import("db/visits.zig");
pub const commands = @import("db/commands.zig");
pub const jobs = @import("db/jobs.zig");
pub const labels = @import("db/labels.zig");
pub const triggers = @import("db/triggers.zig");

const Allocator = std.mem.Allocator;
const Value = sqbyte.Value;

pub const db_path = paths.localhub_dir ++ "/lh.db";

/// What each version of the schema adds to the one before it. A released one
/// never changes.
const schemas = [_][]const u8{ @embedFile("schema/1.sql"), @embedFile("schema/2.sql"), @embedFile("schema/3.sql"), @embedFile("schema/4.sql"), @embedFile("schema/5.sql"), @embedFile("schema/6.sql"), @embedFile("schema/7.sql"), @embedFile("schema/8.sql"), @embedFile("schema/9.sql"), @embedFile("schema/10.sql"), @embedFile("schema/11.sql"), @embedFile("schema/12.sql"), @embedFile("schema/13.sql") };
const busy_timeout = "PRAGMA busy_timeout = 5000";
/// Makes the database smaller when an attached file is deleted. Only a database
/// without tables takes this setting.
const auto_vacuum = "PRAGMA auto_vacuum = full";

pub const Error = sqbyte.Error || error{
    /// A newer lh wrote the database.
    NewerDatabase,
    /// A value does not fit the type it is read as.
    UnexpectedValue,
};

/// A change that the rules of lh do not allow. `Db.refusal` says why.
pub const RuleError = error{
    InvalidRequest,
    NotFound,
    NotAuthor,
    EditConflict,
    InvalidState,
    BranchHasProposal,
    HasDependents,
    NotApproved,
    UnresolvedComments,
    /// A branch has newer commits than the one the user saw.
    StaleCommit,
    MergeConflict,
    UncommittedChanges,
    FileTooLarge,
    /// A trigger has the command, or it runs.
    CommandInUse,
    /// A required trigger did not succeed at the newest commit.
    CheckNotPassed,
    /// `gh pr create` failed or is not installed.
    PublishFailed,
};

pub const Author = struct {
    kind: enum { human, agent },
    name: []const u8,

    pub fn eql(a: Author, b: Author) bool {
        return a.kind == b.kind and std.mem.eql(u8, a.name, b.name);
    }
};

/// A value that is bytes, not text.
pub const Blob = struct { bytes: []const u8 };

/// Who makes a change, and when: UTC as "2026-01-31T09:15:00Z".
pub const By = struct { author: Author, at: []const u8 };

pub const Db = struct {
    gpa: Allocator,
    handle: *sqbyte.Database,
    handle_allocator: HandleAllocator,
    /// Why the last change was refused.
    refusal: []u8 = &.{},

    /// What sqbyte allocates from. A debug build keeps the stack trace of each
    /// allocation, which takes most of the time as sqbyte makes so many, so there
    /// it gets an allocator that finds leaks without them.
    const HandleAllocator = if (builtin.mode == .debug) *std.heap.SafeAllocator else void;

    /// Opens the database, creating it if missing and bringing an older one up to
    /// date. `:memory:` keeps it in memory.
    pub fn open(gpa: Allocator, path: []const u8) Error!Db {
        var db = try openHandle(gpa, path);
        errdefer db.close();
        try db.handle.exec(busy_timeout);
        if (try db.version() == 0) try db.handle.exec(auto_vacuum);
        if (try db.version() < schemas.len) try db.upgrade();
        if (try db.version() > schemas.len) return error.NewerDatabase;
        return db;
    }

    var test_image: []const u8 = &.{};

    /// An empty database in memory for a test. The schema is built once and then
    /// copied, as building it takes longer than most tests.
    pub fn openForTest() !Db {
        if (test_image.len == 0) {
            var built = try open(testing.allocator, ":memory:");
            defer built.close();
            test_image = try built.handle.serialize(std.heap.page_allocator);
        }
        var db = try openHandle(testing.allocator, ":memory:");
        errdefer db.close();
        try db.handle.deserialize(test_image);
        return db;
    }

    fn openHandle(gpa: Allocator, path: []const u8) !Db {
        if (HandleAllocator == void) return .{ .gpa = gpa, .handle = try .open(gpa, path, .{}), .handle_allocator = {} };
        const untraced = try gpa.create(std.heap.SafeAllocator);
        errdefer gpa.destroy(untraced);
        untraced.* = .init(std.heap.page_allocator, .{ .stack_trace_frames = 0 });
        errdefer _ = untraced.deinit();
        return .{ .gpa = gpa, .handle = try .open(untraced.allocator(), path, .{}), .handle_allocator = untraced };
    }

    pub fn close(db: *Db) void {
        db.gpa.free(db.refusal);
        db.handle.close();
        if (HandleAllocator == void) return;
        const leaks = db.handle_allocator.deinit();
        db.gpa.destroy(db.handle_allocator);
        if (leaks != 0) std.debug.panic("sqbyte leaked {d} allocations", .{leaks});
    }

    /// Keeps the reason and returns `err`.
    pub fn refuse(db: *Db, err: anytype, comptime format: []const u8, args: anytype) (@TypeOf(err) || Allocator.Error) {
        const refusal = try std.fmt.allocPrint(db.gpa, format, args);
        db.gpa.free(db.refusal);
        db.refusal = refusal;
        return err;
    }

    /// Why a call failed, in words for the user. Null if the database has nothing to say.
    pub fn explain(db: *Db, err: anyerror) ?[]const u8 {
        inline for (comptime std.meta.fieldNames(RuleError)) |name| {
            if (err == @field(anyerror, name)) return db.refusal;
        }
        inline for (comptime std.meta.fieldNames(sqbyte.Error)) |name| {
            if (err == @field(anyerror, name)) return db.handle.errorMessage(@field(sqbyte.Error, name));
        }
        return null;
    }

    pub fn begin(db: *Db) Error!void {
        try db.handle.exec("BEGIN IMMEDIATE");
    }

    pub fn commit(db: *Db) Error!void {
        try db.handle.exec("COMMIT");
    }

    /// For `errdefer`: does nothing if the transaction is over already.
    pub fn rollback(db: *Db) void {
        db.handle.rollback() catch {};
    }

    /// Foreign keys are off meanwhile, so that a table can be made anew: dropping
    /// it would delete the rows that point to it.
    fn upgrade(db: *Db) Error!void {
        try db.handle.exec("PRAGMA foreign_keys = OFF");
        defer db.handle.exec("PRAGMA foreign_keys = ON") catch {};
        try db.begin();
        errdefer db.rollback();
        // Another process may have done it while this one waited.
        const current = try db.version();
        if (current < schemas.len) {
            for (schemas[current..]) |schema| try db.handle.exec(schema);
            try db.handle.exec(std.fmt.comptimePrint("PRAGMA user_version = {d}", .{schemas.len}));
            const statement = try db.prepare("PRAGMA foreign_key_check", .{});
            defer statement.deinit();
            if (try statement.step()) return error.Constraint;
        }
        try db.commit();
    }

    fn version(db: *Db) Error!u32 {
        const statement = try db.prepare("PRAGMA user_version", .{});
        defer statement.deinit();
        return if (try statement.step()) readValue(u32, statement.column(0)) else 0;
    }

    /// Runs one statement and ignores its rows. `args` is a tuple for the `?`s.
    pub fn run(db: *Db, sql: []const u8, args: anytype) Error!void {
        const statement = try db.prepare(sql, args);
        defer statement.deinit();
        while (try statement.step()) {}
    }

    /// The id of the last row that `run` inserted.
    pub fn lastId(db: *Db) Error!u32 {
        return std.math.cast(u32, db.handle.last_insert_rowid) orelse error.UnexpectedValue;
    }

    /// The rows as `T`s. The fields of `T`, with those of structs in it, are the
    /// columns in order. `arena` owns the text.
    pub fn all(db: *Db, arena: Allocator, comptime T: type, sql: []const u8, args: anytype) Error![]T {
        const statement = try db.prepare(sql, args);
        defer statement.deinit();
        var rows: std.ArrayList(T) = .empty;
        while (try statement.step()) try rows.append(arena, try readRow(arena, T, statement));
        return rows.items;
    }

    /// The first row, or null if there is none.
    pub fn first(db: *Db, arena: Allocator, comptime T: type, sql: []const u8, args: anytype) Error!?T {
        const statement = try db.prepare(sql, args);
        defer statement.deinit();
        return if (try statement.step()) try readRow(arena, T, statement) else null;
    }

    fn prepare(db: *Db, sql: []const u8, args: anytype) Error!*sqbyte.Statement {
        const statement = try db.handle.prepare(sql);
        errdefer statement.deinit();
        std.debug.assert(statement.parameterCount() == args.len);
        inline for (args, 1..) |arg, i| try statement.bindValue(i, toValue(arg));
        return statement;
    }
};

fn toValue(arg: anytype) Value {
    if (@TypeOf(arg) == Blob) return .{ .blob = arg.bytes };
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
    var next_column: usize = 0;
    const row = try readColumns(arena, T, statement, &next_column);
    std.debug.assert(statement.columnCount() == next_column);
    return row;
}

fn readColumns(arena: Allocator, comptime T: type, statement: *const sqbyte.Statement, next_column: *usize) Error!T {
    if (T != Blob and @typeInfo(T) == .@"struct") {
        var row: T = undefined;
        inline for (@typeInfo(T).@"struct".field_names) |name| {
            @field(row, name) = try readColumns(arena, @FieldType(T, name), statement, next_column);
        }
        return row;
    }
    const read = try readValue(T, statement.column(next_column.*));
    next_column.* += 1;
    return switch (T) {
        []const u8 => try arena.dupe(u8, read),
        ?[]const u8 => if (read) |text| try arena.dupe(u8, text) else null,
        Blob => .{ .bytes = try arena.dupe(u8, read.bytes) },
        else => read,
    };
}

fn readValue(comptime T: type, value: Value) error{UnexpectedValue}!T {
    if (T == Blob) return if (value == .blob) .{ .bytes = value.blob } else error.UnexpectedValue;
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

test {
    _ = @import("db/test.zig");
}

const insert_item =
    "INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES (?, ?, 'human', 'user', ?3, ?3)";
const test_time = "2026-01-31T09:15:00Z";

test "rows are read as a struct" {
    var db: Db = try .openForTest();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Item = struct { id: u32, kind: items.Kind, title: []const u8, author: Author, is_deleted: bool, reason: ?[]const u8 };
    const select = "SELECT id, kind, title, author_kind, author, is_deleted, NULL FROM items WHERE id = ?";

    try db.run(insert_item, .{ .proposal, "ログイン", test_time });
    const item = (try db.first(arena.allocator(), Item, select, .{1})).?;
    try testing.expectEqual(1, item.id);
    try testing.expectEqual(.proposal, item.kind);
    try testing.expectEqualStrings("ログイン", item.title);
    try testing.expect(item.author.eql(.{ .kind = .human, .name = "user" }));
    try testing.expect(!item.is_deleted);
    try testing.expectEqual(null, item.reason);
    try testing.expectEqual(null, try db.first(arena.allocator(), Item, select, .{2}));
    try testing.expectEqual(1, (try db.all(arena.allocator(), Item, select, .{1})).len);
}

test "a value of another type is an error" {
    var db: Db = try .openForTest();
    defer db.close();
    const Row = struct { value: u8 };
    for ([_][]const u8{ "SELECT 'text'", "SELECT NULL", "SELECT 256" }) |sql| {
        try testing.expectError(error.UnexpectedValue, db.first(testing.allocator, Row, sql, .{}));
    }
}

test "the schema refuses rows that break its rules" {
    var db: Db = try .openForTest();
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
        var db: Db = try .open(testing.allocator, path);
        defer db.close();
        try db.run(insert_item, .{ .issue, "Kept", test_time });
        try db.begin();
        try db.run(insert_item, .{ .issue, "Lost", test_time });
        db.rollback();
    }
    {
        var db: Db = try .open(testing.allocator, path);
        defer db.close();
        const count = (try db.first(testing.allocator, Count, "SELECT count(*) FROM items", .{})).?;
        try testing.expectEqual(1, count.items);
        const Mode = struct { auto_vacuum: u8 };
        const full = 1;
        try testing.expectEqual(full, (try db.first(testing.allocator, Mode, "PRAGMA auto_vacuum", .{})).?.auto_vacuum);
        try db.run(std.fmt.comptimePrint("PRAGMA user_version = {d}", .{schemas.len + 1}), .{});
    }
    try testing.expectError(error.NewerDatabase, Db.open(testing.allocator, path));
}

test "a database of the first version gets the newer tables and keeps its rows" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(1, path, "INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES ('issue', 'Kept', 'human', 'user', '', '')");
    defer db.close();
    const Count = struct { items: u32, relations: u32 };
    const count = try db.first(testing.allocator, Count, "SELECT (SELECT count(*) FROM items), (SELECT count(*) FROM issue_relations)", .{});
    try testing.expectEqual(Count{ .items = 1, .relations = 0 }, count.?);
    try testing.expectEqual(schemas.len, try db.version());
}

/// A database of an older version with `setup` run on it, brought up to date.
fn openVersion(comptime number: u32, path: []const u8, setup: []const u8) !Db {
    {
        var old = try Db.openHandle(testing.allocator, path);
        defer old.close();
        for (schemas[0..number]) |schema| try old.handle.exec(schema);
        try old.handle.exec(std.fmt.comptimePrint("PRAGMA user_version = {d}", .{number}));
        try old.handle.exec(setup);
    }
    return .open(testing.allocator, path);
}

test "drafts, merged proposals and blocked issues become states with marks" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(6, path,
        \\INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES
        \\  ('issue', 'Blocked', 'human', 'user', '', ''), ('issue', 'Closed', 'human', 'user', '', ''),
        \\  ('proposal', 'Draft', 'human', 'user', '', ''), ('proposal', 'Merged', 'human', 'user', '', ''),
        \\  ('proposal', 'Closed', 'human', 'user', '', ''), ('proposal', 'Open', 'human', 'user', '', '');
        \\INSERT INTO issues (item_id, status, blocked_reason, slug, closed_at) VALUES (1, 'blocked', 'a key', 'b', NULL), (2, 'closed', NULL, 'c', 't');
        \\INSERT INTO issue_branches (issue_id, branch, base_branch, created_at) VALUES (1, 'feature/b', 'main', '');
        \\INSERT INTO proposals (item_id, state, branch, base_branch, merge_commit, finished_at) VALUES
        \\  (3, 'draft', NULL, 'main', NULL, NULL), (4, 'merged', 'feature/b', 'main', 'm1', 't'),
        \\  (5, 'closed', 'feature/b', 'main', NULL, 't'), (6, 'open', 'feature/b', 'main', NULL, NULL);
        \\INSERT INTO proposal_issues (proposal_id, issue_id) VALUES (4, 1);
        \\INSERT INTO legacy_reviews (review_id, proposal_id) VALUES (1, 5);
    );
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const expected = [_][]const u8{ "open (blocked)", "closed", "open (draft)", "closed (merged)", "closed", "open" };
    for (expected, 1..) |text, id| {
        const item = try items.get(&db, a, @intCast(id));
        try testing.expectEqualStrings(text, items.describe(item.state, item.mark));
    }
    try testing.expectEqualStrings("a key", (try issues.get(&db, a, 1)).blocked_reason.?);
    try testing.expectEqualStrings("m1", (try proposals.get(&db, a, 4)).merge_commit.?);
    try testing.expectEqual(1, (try issues.listBranches(&db, a, 1)).len);
    try testing.expectEqual(1, (try proposals.listIssues(&db, a, 4)).len);
    try testing.expectEqual(5, try proposals.findByReview(&db, a, 1));
    try testing.expectEqual(6, try proposals.findOpen(&db, a, "feature/b"));
    try testing.expectError(error.Constraint, db.run("INSERT INTO proposals (item_id, state, branch, base_branch) VALUES (3, 'open', 'feature/b', 'main')", .{}));
    try testing.expectError(error.Constraint, db.run("UPDATE issues SET blocked_reason = 'x' WHERE item_id = 2", .{}));
    try testing.expectError(error.Constraint, db.run("UPDATE proposals SET is_draft = 1 WHERE item_id = 5", .{}));
    try testing.expectError(error.Constraint, db.run("UPDATE proposals SET merge_commit = 'x' WHERE item_id = 6", .{}));
    try testing.expectError(error.Constraint, db.run("UPDATE proposals SET branch = NULL WHERE item_id = 6", .{}));
    // Foreign keys are on again.
    try testing.expectError(error.Constraint, db.run("INSERT INTO issue_branches (issue_id, branch, base_branch, created_at) VALUES (9, 'x', 'main', '')", .{}));
}

test "old revisions were made by the author" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(8, path,
        \\INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES ('issue', 'I', 'human', 'user', '', '');
        \\INSERT INTO comments (item_id, number, body, author_kind, author, created_at) VALUES (1, 1, 'C', 'agent', 'claude-code', '');
        \\INSERT INTO revisions (item_id, comment_id, title, body, replaced_at) VALUES (1, NULL, 'Old', 'B', 't'), (1, 1, NULL, 'Old', 't');
    );
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expect((try items.listRevisions(&db, a, 1))[0].replaced_by.eql(.{ .kind = .human, .name = "user" }));
    try testing.expect((try comments.listRevisions(&db, a, 1, 1))[0].replaced_by.eql(.{ .kind = .agent, .name = "claude-code" }));
}

test "issues keep their types and parents when appearance is added" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(11, path,
        \\INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES
        \\  ('issue', 'Big', 'human', 'user', '', ''), ('issue', 'Part', 'human', 'user', '', '');
        \\INSERT INTO issues (item_id, state, slug, issue_type, parent_id) VALUES (1, 'open', 'big', 'bug', NULL), (2, 'open', 'part', 'feature', 1);
    );
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const part = try issues.get(&db, a, 2);
    try testing.expectEqual(issues.IssueType.feature, part.issue_type);
    try testing.expectEqual(1, part.parent_id);
    try testing.expectEqual(issues.IssueType.bug, (try issues.get(&db, a, 1)).issue_type);
    try db.run("UPDATE issues SET issue_type = 'appearance' WHERE item_id = 2", .{});
    // The parent must be an issue, and the index is there again.
    try testing.expectError(error.Constraint, db.run("UPDATE issues SET parent_id = 9 WHERE item_id = 2", .{}));
    try testing.expect(try db.first(a, struct { name: []const u8 }, "SELECT name FROM sqlite_master WHERE name = 'issues_parent_id'", .{}) != null);
}

test "events are kept when base_changed is added" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(12, path,
        \\INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES ('proposal', 'P', 'human', 'user', '', '');
        \\INSERT INTO proposals (item_id, state, is_draft, branch, base_branch) VALUES (1, 'open', 0, 'form', 'main');
        \\INSERT INTO events (item_id, kind, commit_hash, author_kind, author, created_at) VALUES (1, 'approved', 'abc', 'human', 'user', '');
    );
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const events = try items.listEvents(&db, a, 1);
    try testing.expectEqual(1, events.len);
    try testing.expectEqual(items.EventKind.approved, events[0].kind);
    try db.run("INSERT INTO events (item_id, kind, detail, author_kind, author, created_at) VALUES (1, 'base_changed', 'main dev', 'human', 'user', '')", .{});
    try testing.expectError(error.Constraint, db.run("INSERT INTO events (item_id, kind, author_kind, author, created_at) VALUES (1, 'base_changed', 'human', 'user', '')", .{}));
    try testing.expect(try db.first(a, struct { name: []const u8 }, "SELECT name FROM sqlite_master WHERE name = 'events_item_id'", .{}) != null);
}

test "Proposal Check and After Merge become triggers with their jobs and runs" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(5, path,
        \\INSERT INTO items (kind, title, author_kind, author, created_at, updated_at) VALUES ('proposal', 'P', 'human', 'user', '', '');
        \\INSERT INTO proposals (item_id, state, branch, base_branch) VALUES (1, 'open', 'feature/x', 'main');
        \\INSERT INTO commands (name, line, created_at, updated_at) VALUES ('test', 'true', '', ''), ('lint', 'true', '', ''), ('build', 'true', '', '');
        \\INSERT INTO proposal_check_commands (position, command_id) VALUES (0, 2), (1, 1);
        \\UPDATE proposal_check_settings SET is_required = 1;
        \\INSERT INTO after_merge_commands (position, command_id) VALUES (0, 3);
        \\INSERT INTO jobs (origin, proposal_id, branch, commit_hash, worktree, state, author_kind, author, created_at)
        \\  VALUES ('proposal_check', 1, 'feature/x', 'c1', 'w', 'failed', 'human', 'user', ''),
        \\         ('after_merge', 1, 'main', 'm1', 'w', 'waiting', 'human', 'user', '');
        \\INSERT INTO jobs (origin, command_id, branch, worktree, state, author_kind, author, created_at)
        \\  VALUES ('cli', 1, 'main', 'here', 'succeeded', 'human', 'user', '');
        \\INSERT INTO runs (job_id, position, command_id, name, line, state, started_at) VALUES (1, 0, 2, 'lint', 'true', 'failed', ''), (3, 0, 1, 'test', 'true', 'succeeded', '');
    );
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const all = try triggers.list(&db, a);
    try testing.expectEqual(2, all.len);
    try testing.expectEqualStrings("proposal-check", all[0].name);
    try testing.expectEqualSlices(triggers.Event, &.{.proposal}, try triggers.listEvents(&db, a, all[0].id));
    try testing.expect(all[0].is_required);
    try testing.expectEqualStrings("after-merge", all[1].name);
    try testing.expectEqualSlices(triggers.Event, &.{.merged}, try triggers.listEvents(&db, a, all[1].id));
    const checked = try triggers.listCommands(&db, a, all[0].id);
    try testing.expectEqual(2, checked.len);
    try testing.expectEqualStrings("lint", checked[0].name);
    try testing.expectEqualStrings("test", checked[1].name);

    const check = try jobs.get(&db, a, 1);
    try testing.expectEqual(.trigger, check.origin);
    try testing.expectEqual(all[0].id, check.trigger_id.?);
    try testing.expectEqualStrings("proposal-check", check.trigger_name.?);
    try testing.expectEqual(.proposal, check.event.?);
    const after = try jobs.get(&db, a, 2);
    try testing.expectEqual(.merged, after.event.?);
    try testing.expectEqualStrings("feature/x", after.branch.?);
    try testing.expectEqual(1, (try jobs.listCommands(&db, a, after.id)).len);
    try testing.expectEqual(.cli, (try jobs.get(&db, a, 3)).origin);
    try testing.expectEqual(2, (try jobs.listRunsOf(&db, a, null, 10)).len);
    try testing.expectEqualStrings("proposal-check", (try jobs.getRunEntry(&db, a, 1)).trigger_name.?);

    const next = try jobs.create(&db, .{ .origin = .cli, .command_id = 1, .worktree = "here" }, .{ .author = .{ .kind = .human, .name = "user" }, .at = test_time });
    try testing.expectEqual(4, next);
    try testing.expectError(error.CommandInUse, commands.delete(&db, a, 3));
}

test "Proposal Check and After Merge without commands become no triggers" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/lh.db", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var db = try openVersion(5, path, "UPDATE proposal_check_settings SET is_required = 1");
    defer db.close();
    try testing.expectEqual(0, (try triggers.list(&db, testing.allocator)).len);
}
