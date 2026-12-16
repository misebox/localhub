//! What each Claude Code session worked on with lh, and which requests it was
//! told about. One file per session, with the lines `item <id>` and `told <event>`.

const std = @import("std");
const Io = std.Io;
const files = @import("files.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;

const dir = paths.localhub_dir ++ "/tmp/ask-sessions";
const lock_path = dir ++ ".lock";
const max_size = 1 << 20;

const Kind = enum { item, told };

pub const Session = struct {
    arena: Allocator,
    io: Io,
    id: []const u8,

    /// Null if the id cannot name a file.
    pub fn init(arena: Allocator, io: Io, id: []const u8) ?Session {
        if (id.len == 0 or id.len > 128) return null;
        for (id) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return null;
        return .{ .arena = arena, .io = io, .id = id };
    }

    pub fn addItems(session: Session, ids: []const u32) !void {
        var lock: lock_mod.Lock = try .acquire(session.io, lock_path);
        defer lock.release();
        try session.add(.item, ids, try session.read());
    }

    /// Keeps the session from being told about a request, such as its own.
    pub fn addTold(session: Session, request: u32) !void {
        var lock: lock_mod.Lock = try .acquire(session.io, lock_path);
        defer lock.release();
        try session.add(.told, &.{request}, try session.read());
    }

    pub fn hasItems(session: Session) !bool {
        return (try session.read()).items.len > 0;
    }

    pub const Candidate = struct { request: u32, item: u32 };

    /// Which requests to tell the session about now, as one flag per candidate.
    /// They are not returned again.
    pub fn take(session: Session, candidates: []const Candidate, only_own_items: bool) ![]const bool {
        var lock: lock_mod.Lock = try .acquire(session.io, lock_path);
        defer lock.release();
        const known = try session.read();
        const flags = try session.arena.alloc(bool, candidates.len);
        var taken: std.ArrayList(u32) = .empty;
        for (candidates, flags) |candidate, *flag| {
            flag.* = !contains(known.told, candidate.request) and
                (!only_own_items or contains(known.items, candidate.item));
            if (flag.*) try taken.append(session.arena, candidate.request);
        }
        try session.add(.told, taken.items, known);
        return flags;
    }

    const Known = struct { items: []const u32, told: []const u32 };

    fn read(session: Session) !Known {
        const content = try files.readOptional(session.io, session.arena, try session.path(), max_size) orelse "";
        return parse(session.arena, content);
    }

    fn path(session: Session) ![]const u8 {
        return std.fs.path.join(session.arena, &.{ dir, session.id });
    }

    fn add(session: Session, kind: Kind, ids: []const u32, known: Known) !void {
        const present = if (kind == .item) known.items else known.told;
        var lines: std.ArrayList(u8) = .empty;
        for (ids) |id| if (!contains(present, id)) try lines.print(session.arena, "{t} {d}\n", .{ kind, id });
        if (lines.items.len == 0) return;
        try Io.Dir.cwd().createDirPath(session.io, dir);
        try files.appendOrCreate(session.io, try session.path(), lines.items);
    }
};

fn parse(arena: Allocator, content: []const u8) !Session.Known {
    var found: std.EnumArray(Kind, std.ArrayList(u32)) = .initFill(.empty);
    var lines = std.mem.tokenizeScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        const kind = std.meta.stringToEnum(Kind, line[0..space]) orelse continue;
        const id = std.fmt.parseInt(u32, line[space + 1 ..], 10) catch continue;
        try found.getPtr(kind).append(arena, id);
    }
    return .{ .items = found.get(.item).items, .told = found.get(.told).items };
}

fn contains(ids: []const u32, id: u32) bool {
    return std.mem.findScalar(u32, ids, id) != null;
}

const testing = std.testing;

test parse {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const known = try parse(arena.allocator(), "item 13\ntold 57\nbroken\nitem 2\nitem x\n");
    try testing.expectEqualSlices(u32, &.{ 13, 2 }, known.items);
    try testing.expectEqualSlices(u32, &.{57}, known.told);
}

test "a session id that is a path is refused" {
    for ([_][]const u8{ "", "../x", "a/b", "a.b" }) |id| {
        try testing.expectEqual(null, Session.init(testing.allocator, testing.io, id));
    }
    try testing.expect(Session.init(testing.allocator, testing.io, "d88c7bab-d822") != null);
}
