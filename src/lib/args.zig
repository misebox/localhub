const std = @import("std");
const Io = std.Io;
const cli = @import("cli.zig");

/// Walks the arguments of one command.
pub const Args = struct {
    io: Io,
    list: []const [:0]const u8,
    /// Shown when an argument is wrong, without the "usage: " before it.
    usage: []const u8,
    index: usize = 0,

    pub fn next(args: *Args) ?[]const u8 {
        if (args.index == args.list.len) return null;
        defer args.index += 1;
        return args.list[args.index];
    }

    /// The value after `arg` if `arg` is the option `name`.
    pub fn option(args: *Args, arg: []const u8, name: []const u8) ?[]const u8 {
        if (!std.mem.eql(u8, arg, name)) return null;
        return args.next() orelse cli.fail(args.io, "{s} needs a value (usage: {s})", .{ name, args.usage });
    }

    /// The value after `arg`, one of the names of `T`, if `arg` is the option `name`.
    pub fn enumOption(args: *Args, comptime T: type, arg: []const u8, name: []const u8) ?T {
        const value = args.option(arg, name) orelse return null;
        return std.meta.stringToEnum(T, value) orelse {
            const names = comptime names: {
                var text: []const u8 = "";
                for (std.meta.fieldNames(T), 0..) |field, i| text = text ++ (if (i > 0) ", " else "") ++ field;
                break :names text;
            };
            cli.fail(args.io, "{s} must be one of {s}: {s}", .{ name, names, value });
        };
    }

    /// Whether the rest of the arguments is `--json`; any other is unexpected.
    pub fn restIsJson(args: *Args) bool {
        var is_json = false;
        while (args.next()) |arg| {
            if (isFlag(arg, "--json")) is_json = true else args.unexpected(arg);
        }
        return is_json;
    }

    pub fn fail(args: *const Args) noreturn {
        cli.fail(args.io, "usage: {s}", .{args.usage});
    }

    pub fn unexpected(args: *const Args, arg: []const u8) noreturn {
        cli.fail(args.io, "unexpected argument: {s} (usage: {s})", .{ arg, args.usage });
    }
};

pub fn isFlag(arg: []const u8, name: []const u8) bool {
    return std.mem.eql(u8, arg, name);
}

pub fn isOption(arg: []const u8) bool {
    return arg.len > 1 and arg[0] == '-';
}

/// What a command is about: `13` or `#13`, and `13.2` for a comment.
pub const Target = struct { item: u32, comment: ?u32 = null };

pub fn parseTarget(text: []const u8) ?Target {
    const digits = if (std.mem.startsWith(u8, text, "#")) text[1..] else text;
    const dot = std.mem.findScalar(u8, digits, '.') orelse return .{ .item = parseNumber(digits) orelse return null };
    return .{
        .item = parseNumber(digits[0..dot]) orelse return null,
        .comment = parseNumber(digits[dot + 1 ..]) orelse return null,
    };
}

pub fn parseNumber(text: []const u8) ?u32 {
    for (text) |c| if (!std.ascii.isDigit(c)) return null;
    const number = std.fmt.parseInt(u32, text, 10) catch return null;
    return if (number == 0) null else number;
}

/// "3,5" or "#3, #5" as numbers.
pub fn parseIds(arena: std.mem.Allocator, text: []const u8) !?[]const u32 {
    var ids: std.ArrayList(u32) = .empty;
    var parts = std.mem.splitScalar(u8, text, ',');
    while (parts.next()) |raw| {
        const part = std.mem.trim(u8, raw, " \t#");
        if (part.len > 0) try ids.append(arena, parseNumber(part) orelse return null);
    }
    return ids.items;
}

/// A file and a line of it: `src/a.zig:12`, or `src/a.zig` for the whole file.
pub const Location = struct { path: []const u8, line: ?u32 = null };

pub fn parseLocation(text: []const u8) ?Location {
    const colon = std.mem.findScalarLast(u8, text, ':') orelse return if (text.len > 0) .{ .path = text } else null;
    if (colon == 0) return null;
    return .{ .path = text[0..colon], .line = parseNumber(text[colon + 1 ..]) orelse return null };
}

const testing = std.testing;

test parseTarget {
    try testing.expectEqual(Target{ .item = 13 }, parseTarget("#13"));
    try testing.expectEqual(Target{ .item = 13, .comment = 2 }, parseTarget("13.2"));
    for ([_][]const u8{ "", "#", "13.", ".2", "13.2.1", "+1", "0", "x" }) |text| try testing.expectEqual(null, parseTarget(text));
}

test parseIds {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualSlices(u32, &.{ 3, 5 }, (try parseIds(arena.allocator(), "3, #5")).?);
    try testing.expectEqual(0, (try parseIds(arena.allocator(), "")).?.len);
    try testing.expectEqual(null, try parseIds(arena.allocator(), "3,x"));
}

test parseLocation {
    const location = parseLocation("src/a.zig:12").?;
    try testing.expectEqualStrings("src/a.zig", location.path);
    try testing.expectEqual(12, location.line);
    try testing.expectEqual(null, parseLocation("src/a.zig").?.line);
    for ([_][]const u8{ "", ":3", "a:", "a:0" }) |text| try testing.expectEqual(null, parseLocation(text));
}
