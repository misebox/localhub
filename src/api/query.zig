//! The part of a URL after "?".

const std = @import("std");
const Db = @import("../lib/db.zig").Db;
const refs = @import("../lib/refs.zig");

const Allocator = std.mem.Allocator;

pub const Query = struct {
    /// As in the URL: "state=open&q=a+b".
    text: []const u8 = "",

    /// Null if it is missing.
    pub fn get(query: Query, db: *Db, arena: Allocator, name: []const u8) !?[]const u8 {
        const raw = query.find(name) orelse return null;
        const spaced = try arena.dupe(u8, raw);
        std.mem.replaceScalar(u8, spaced, '+', ' ');
        return try refs.decode(arena, spaced) orelse db.refuse(error.InvalidRequest, "invalid {s}", .{name});
    }

    pub fn getNumber(query: Query, db: *Db, arena: Allocator, name: []const u8) !?u32 {
        const value = try query.get(db, arena, name) orelse return null;
        const number = std.fmt.parseInt(u32, value, 10) catch 0;
        return if (number > 0) number else db.refuse(error.InvalidRequest, "{s} must be a positive number", .{name});
    }

    /// Every value of a name that is given more than once, such as label=a&label=b.
    pub fn getAll(query: Query, db: *Db, arena: Allocator, name: []const u8) ![]const []const u8 {
        var values: std.ArrayList([]const u8) = .empty;
        var pairs = std.mem.splitScalar(u8, query.text, '&');
        while (pairs.next()) |pair| {
            const equals = std.mem.findScalar(u8, pair, '=') orelse pair.len;
            if (!std.mem.eql(u8, pair[0..equals], name)) continue;
            try values.append(arena, try (Query{ .text = pair }).get(db, arena, name) orelse continue);
        }
        return values.items;
    }

    pub fn has(query: Query, name: []const u8) bool {
        return query.find(name) != null;
    }

    /// As it is in the URL, with its percent signs.
    pub fn find(query: Query, name: []const u8) ?[]const u8 {
        var pairs = std.mem.splitScalar(u8, query.text, '&');
        while (pairs.next()) |pair| {
            const equals = std.mem.findScalar(u8, pair, '=') orelse pair.len;
            if (std.mem.eql(u8, pair[0..equals], name)) return pair[@min(equals + 1, pair.len)..];
        }
        return null;
    }
};

pub const Page = struct {
    number: u32,
    size: u32,

    const default_size = 50;

    pub fn of(query: Query, db: *Db, arena: Allocator) !Page {
        return .{
            .number = try query.getNumber(db, arena, "page") orelse 1,
            .size = try query.getNumber(db, arena, "perPage") orelse default_size,
        };
    }

    pub fn start(page: Page) usize {
        return @as(usize, page.number - 1) * page.size;
    }
};

test Query {
    var db: Db = try .open(std.testing.allocator, ":memory:");
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const query: Query = .{ .text = "q=a+b%2B&page=2&download&perPage=0&at=%0A" };
    try std.testing.expectEqualStrings("a b+", (try query.get(&db, arena.allocator(), "q")).?);
    try std.testing.expectEqual(null, try query.get(&db, arena.allocator(), "state"));
    try std.testing.expectEqual(2, try query.getNumber(&db, arena.allocator(), "page"));
    try std.testing.expect(query.has("download"));
    try std.testing.expectError(error.InvalidRequest, query.getNumber(&db, arena.allocator(), "perPage"));
    try std.testing.expectError(error.InvalidRequest, query.get(&db, arena.allocator(), "at"));
    const labels: Query = .{ .text = "label=a+b&q=x&label=%E8%A8%AD" };
    const found = try labels.getAll(&db, arena.allocator(), "label");
    try std.testing.expectEqual(2, found.len);
    try std.testing.expectEqualStrings("a b", found[0]);
    try std.testing.expectEqualStrings("設", found[1]);
}
