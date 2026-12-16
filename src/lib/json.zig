//! Writes values as the JSON of the API.
//!
//! - Field names become camelCase: `created_at` is `createdAt`.
//! - A tuple of structs is one object with the fields of all of them.
//! - A union is the object of its payload with the tag as `kind`.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// Text that is JSON already.
pub const Raw = struct { json: []const u8 };

pub fn text(arena: Allocator, value: anytype) ![]const u8 {
    var out: Writer.Allocating = .init(arena);
    write(&out.writer, value) catch return error.OutOfMemory;
    return out.written();
}

pub fn write(w: *Writer, value: anytype) Writer.Error!void {
    const T = @TypeOf(value);
    if (T == Raw) return w.writeAll(value.json);
    switch (@typeInfo(T)) {
        .null => try w.writeAll("null"),
        .optional => if (value) |some| try write(w, some) else try w.writeAll("null"),
        .bool => try w.writeAll(if (value) "true" else "false"),
        .int, .comptime_int => try w.print("{d}", .{value}),
        .@"enum", .enum_literal => try writeString(w, @tagName(value)),
        .@"struct", .@"union" => {
            var is_first = true;
            try w.writeByte('{');
            try writeFields(w, value, &is_first);
            try w.writeByte('}');
        },
        .pointer => |pointer| {
            if (pointer.size == .one) return switch (@typeInfo(pointer.child)) {
                .array => write(w, @as([]const std.meta.Elem(T), value)),
                else => write(w, value.*),
            };
            if (pointer.child == u8) return writeString(w, value);
            try w.writeByte('[');
            for (value, 0..) |element, i| {
                if (i > 0) try w.writeByte(',');
                try write(w, element);
            }
            try w.writeByte(']');
        },
        else => @compileError("no JSON for " ++ @typeName(T)),
    }
}

fn writeFields(w: *Writer, value: anytype, is_first: *bool) Writer.Error!void {
    switch (@typeInfo(@TypeOf(value))) {
        .@"union" => switch (value) {
            inline else => |payload, tag| {
                try writeName(w, "kind", is_first);
                try writeString(w, @tagName(tag));
                try writeFields(w, payload, is_first);
            },
        },
        .@"struct" => |info| inline for (info.field_names) |name| {
            if (info.is_tuple) {
                try writeFields(w, @field(value, name), is_first);
            } else {
                try writeName(w, comptime &camelCase(name), is_first);
                try write(w, @field(value, name));
            }
        },
        else => @compileError("not an object: " ++ @typeName(@TypeOf(value))),
    }
}

fn writeName(w: *Writer, name: []const u8, is_first: *bool) Writer.Error!void {
    if (!is_first.*) try w.writeByte(',');
    is_first.* = false;
    try w.print("\"{s}\":", .{name});
}

fn writeString(w: *Writer, string: []const u8) Writer.Error!void {
    try std.json.Stringify.encodeJsonString(string, .{}, w);
}

/// "created_at" as "createdAt".
pub fn camelCase(comptime name: []const u8) [name.len - std.mem.countScalar(u8, name, '_')]u8 {
    var out: [name.len - std.mem.countScalar(u8, name, '_')]u8 = undefined;
    var len: usize = 0;
    var is_upper = false;
    for (name) |c| {
        if (c == '_') {
            is_upper = true;
            continue;
        }
        out[len] = if (is_upper) std.ascii.toUpper(c) else c;
        len += 1;
        is_upper = false;
    }
    return out;
}

const testing = std.testing;

test write {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Part = union(enum) { merged: struct { text: []const u8 }, conflict: struct { line: u32 } };
    const value = .{
        .{ .is_open = true, .closed_at = @as(?[]const u8, null), .ids = @as([]const u32, &.{ 1, 2 }) },
        .{ .state = .not_sure, .parts = @as([]const Part, &.{ .{ .merged = .{ .text = "\"あ\"\n" } }, .{ .conflict = .{ .line = 3 } } }) },
        .{ .counts = Raw{ .json = "{}" } },
    };
    try testing.expectEqualStrings(
        \\{"isOpen":true,"closedAt":null,"ids":[1,2],"state":"not_sure","parts":[{"kind":"merged","text":"\"あ\"\n"},{"kind":"conflict","line":3}],"counts":{}}
    , try text(arena.allocator(), value));
}
