//! What `lh serve` logs: a line for each request that changes something or
//! fails. The newest are kept in memory for the Activity pages until it stops.

const std = @import("std");
const date = @import("date.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Method = std.http.Method;
const Status = std.http.Status;

/// How many entries are kept; older ones are dropped.
pub const capacity = 1000;
const path_max = 200;

/// Whether a request is logged: successful reads are not, as the pages poll often.
pub fn isLogged(method: Method, status: Status) bool {
    return (method != .GET and method != .HEAD) or @backingInt(status) >= 400;
}

pub const Entry = struct {
    /// Seconds since the epoch.
    at: i64,
    method: Method,
    status: u16,
    ms: u32,
    path_buffer: [path_max]u8 = undefined,
    path_len: u8 = 0,

    /// `request_path` has no query: it may hold the token, as may "/auth/<token>", which is shown as "/auth/…".
    pub fn init(at: i64, method: Method, request_path: []const u8, status: Status, ms: i64) Entry {
        const shown = if (std.mem.startsWith(u8, request_path, "/auth/")) "/auth/…" else request_path;
        var entry: Entry = .{ .at = at, .method = method, .status = @backingInt(status), .ms = @intCast(std.math.clamp(ms, 0, std.math.maxInt(u32))) };
        var len = @min(shown.len, path_max);
        // Not in the middle of a character.
        while (len < shown.len and len > 0 and shown[len] & 0xc0 == 0x80) len -= 1;
        @memcpy(entry.path_buffer[0..len], shown[0..len]);
        entry.path_len = @intCast(len);
        return entry;
    }

    pub fn path(entry: *const Entry) []const u8 {
        return entry.path_buffer[0..entry.path_len];
    }

    /// The URL name of the project the path is about, or null.
    pub fn project(entry: *const Entry) ?[]const u8 {
        return projectOf(entry.path());
    }

    /// "16:05:12 PUT /api/projects/x/issues/12/state 200 8ms\n" in `buffer`, with `time` the local "HH:MM:SS".
    pub fn line(entry: *const Entry, buffer: []u8, time: []const u8) []const u8 {
        return std.fmt.bufPrint(buffer, "{s} {t} {s} {d} {d}ms\n", .{ time, entry.method, entry.path(), entry.status, entry.ms }) catch buffer;
    }
};

/// "x" of "/api/projects/x/..." or "/projects/x/...".
pub fn projectOf(path: []const u8) ?[]const u8 {
    for ([_][]const u8{ "/api/projects/", "/projects/" }) |prefix| {
        if (!std.mem.startsWith(u8, path, prefix)) continue;
        const tail = path[prefix.len..];
        const name = tail[0 .. std.mem.findScalar(u8, tail, '/') orelse tail.len];
        return if (name.len == 0) null else name;
    }
    return null;
}

/// An entry as the API gives it.
pub const View = struct {
    /// "2026-01-31T09:15:00Z"
    at: []const u8,
    method: Method,
    path: []const u8,
    status: u16,
    ms: u32,
    project: ?[]const u8,
};

/// The newest entries, for any task.
pub const Log = struct {
    entries: []Entry,
    /// Where the next entry goes.
    next: usize = 0,
    count: usize = 0,
    mutex: Io.Mutex = .init,

    pub fn init(allocator: Allocator, size: usize) !Log {
        return .{ .entries = try allocator.alloc(Entry, size) };
    }

    pub fn add(log: *Log, io: Io, entry: Entry) void {
        log.mutex.lockUncancelable(io);
        defer log.mutex.unlock(io);
        log.entries[log.next] = entry;
        log.next = (log.next + 1) % log.entries.len;
        log.count = @min(log.count + 1, log.entries.len);
    }

    /// Newest first: those of the project with the URL name `project`, or all with null.
    pub fn list(log: *Log, arena: Allocator, io: Io, project: ?[]const u8) ![]View {
        log.mutex.lockUncancelable(io);
        defer log.mutex.unlock(io);
        var views: std.ArrayList(View) = .empty;
        for (0..log.count) |back| {
            const entry = &log.entries[(log.next + log.entries.len - 1 - back) % log.entries.len];
            const of = entry.project();
            if (project) |name| if (!std.mem.eql(u8, of orelse continue, name)) continue;
            try views.append(arena, .{
                .at = try arena.dupe(u8, &date.utc(entry.at)),
                .method = entry.method,
                .path = try arena.dupe(u8, entry.path()),
                .status = entry.status,
                .ms = entry.ms,
                .project = if (of) |name| try arena.dupe(u8, name) else null,
            });
        }
        return views.items;
    }
};

test isLogged {
    try std.testing.expect(!isLogged(.GET, .ok));
    try std.testing.expect(!isLogged(.HEAD, .not_modified));
    try std.testing.expect(isLogged(.GET, .not_found));
    try std.testing.expect(isLogged(.PUT, .ok));
    try std.testing.expect(isLogged(.POST, .created));
}

test "Entry.line" {
    var buffer: [512]u8 = undefined;
    const put: Entry = .init(0, .PUT, "/api/projects/localhub/issues/12/state", .ok, 8);
    try std.testing.expectEqualStrings("16:05:12 PUT /api/projects/localhub/issues/12/state 200 8ms\n", put.line(&buffer, "16:05:12"));
    const auth: Entry = .init(0, .GET, "/auth/0123456789abcdef", .forbidden, 0);
    try std.testing.expectEqualStrings("16:05:12 GET /auth/… 403 0ms\n", auth.line(&buffer, "16:05:12"));
    var long_path: [301]u8 = undefined;
    long_path[0] = '/';
    for (0..150) |i| @memcpy(long_path[1 + 2 * i ..][0..2], "é");
    const long: Entry = .init(0, .GET, &long_path, .not_found, 1);
    try std.testing.expect(std.unicode.utf8ValidateSlice(long.path()));
}

test projectOf {
    try std.testing.expectEqualStrings("x", projectOf("/api/projects/x/issues/1").?);
    try std.testing.expectEqualStrings("x", projectOf("/api/projects/x").?);
    try std.testing.expectEqualStrings("y", projectOf("/projects/y/files/3/a.png").?);
    try std.testing.expectEqual(null, projectOf("/api/projects"));
    try std.testing.expectEqual(null, projectOf("/api/projects/"));
    try std.testing.expectEqual(null, projectOf("/api/update"));
}

test Log {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var log: Log = try .init(arena, 3);
    try std.testing.expectEqual(0, (try log.list(arena, io, null)).len);
    log.add(io, .init(1, .POST, "/api/projects/a/issues", .created, 1));
    log.add(io, .init(2, .PUT, "/api/projects/b/issues/1/state", .ok, 2));
    log.add(io, .init(3, .PATCH, "/api/global-settings", .ok, 3));
    log.add(io, .init(4, .DELETE, "/api/projects/a/labels/x", .ok, 4));

    const all = try log.list(arena, io, null);
    try std.testing.expectEqual(3, all.len);
    try std.testing.expectEqualStrings("/api/projects/a/labels/x", all[0].path);
    try std.testing.expectEqualStrings("1970-01-01T00:00:04Z", all[0].at);
    try std.testing.expectEqual(null, all[1].project);
    try std.testing.expectEqualStrings("b", all[2].project.?);

    const of_a = try log.list(arena, io, "a");
    try std.testing.expectEqual(1, of_a.len);
    try std.testing.expectEqual(4, of_a[0].ms);
}
