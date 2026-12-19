//! The learned patterns of `lh memory`, one JSON object per line.

const std = @import("std");
const date = @import("date.zig");
const files = @import("files.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const path = paths.localhub_dir ++ "/memory/patterns.jsonl";
const lock_path = paths.localhub_dir ++ "/tmp/memory.lock";
const max_file_size = 16 << 20;

pub const Pattern = struct {
    id: []const u8,
    context: []const u8,
    pattern: []const u8,
    /// The day it was added, "2026-01-31".
    ts: []const u8,
};

/// The whole file; empty if there is none. Caller owns the result.
pub fn read(allocator: Allocator, io: Io) ![]u8 {
    return try files.readOptional(io, allocator, path, max_file_size) orelse try allocator.dupe(u8, "");
}

/// The patterns in `content`, oldest first. Lines that are not patterns are left out.
pub fn parse(arena: Allocator, content: []const u8) ![]Pattern {
    var patterns: std.ArrayList(Pattern) = .empty;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const pattern = std.json.parseFromSliceLeaky(Pattern, arena, line, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        };
        try patterns.append(arena, pattern);
    }
    return patterns.items;
}

/// Why a change was refused.
pub const Error = error{ EmptyPattern, PatternNotFound };

pub const default_context = "general";

/// Adds a pattern with the next free id, which it returns: "p001".
pub fn add(arena: Allocator, io: Io, pattern: []const u8, context: []const u8) ![]const u8 {
    if (isBlank(pattern)) return error.EmptyPattern;
    var lock = try lock_mod.Lock.acquire(io, lock_path);
    defer lock.release();

    const content = try read(arena, io);
    var max_id: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const id = recordId(arena, line) orelse continue;
        if (!std.mem.startsWith(u8, id, "p")) continue;
        max_id = @max(max_id, std.fmt.parseInt(u32, id[1..], 10) catch continue);
    }
    const id = try std.fmt.allocPrint(arena, "p{d:0>3}", .{max_id + 1});
    const record = try std.json.Stringify.valueAlloc(arena, Pattern{
        .id = id,
        .context = contextOr(context),
        .pattern = pattern,
        .ts = &date.today(arena, io),
    }, .{});
    const separator = if (content.len > 0 and content[content.len - 1] != '\n') "\n" else "";
    try files.appendOrCreate(io, path, try std.mem.concat(arena, u8, &.{ separator, record, "\n" }));
    return id;
}

/// What `edit` changes; null keeps it.
pub const Change = struct { pattern: ?[]const u8 = null, context: ?[]const u8 = null };

/// Changes the text or the context of a pattern, and returns it.
pub fn edit(arena: Allocator, io: Io, id: []const u8, change: Change) !Pattern {
    if (change.pattern) |pattern| if (isBlank(pattern)) return error.EmptyPattern;
    var lock = try lock_mod.Lock.acquire(io, lock_path);
    defer lock.release();

    const content = try read(arena, io);
    var edited: ?Pattern = null;
    var new_content: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const is_target = if (recordId(arena, line)) |found| std.mem.eql(u8, found, id) else false;
        if (!is_target) {
            try new_content.appendSlice(arena, line);
            try new_content.append(arena, '\n');
            continue;
        }
        var pattern = try std.json.parseFromSliceLeaky(Pattern, arena, line, .{ .ignore_unknown_fields = true });
        if (change.pattern) |text| pattern.pattern = text;
        if (change.context) |context| pattern.context = contextOr(context);
        try new_content.appendSlice(arena, try std.json.Stringify.valueAlloc(arena, pattern, .{}));
        try new_content.append(arena, '\n');
        edited = pattern;
    }
    const pattern = edited orelse return error.PatternNotFound;
    try files.writeAtomic(io, path, new_content.items);
    return pattern;
}

/// Deletes a pattern. Lines that are not patterns are kept.
pub fn forget(arena: Allocator, io: Io, id: []const u8) !void {
    var lock = try lock_mod.Lock.acquire(io, lock_path);
    defer lock.release();

    const content = try read(arena, io);
    var is_removed = false;
    var new_content: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const is_target = if (recordId(arena, line)) |found| std.mem.eql(u8, found, id) else false;
        if (is_target) {
            is_removed = true;
            continue;
        }
        try new_content.appendSlice(arena, line);
        try new_content.append(arena, '\n');
    }
    if (!is_removed) return error.PatternNotFound;
    try files.writeAtomic(io, path, new_content.items);
}

fn isBlank(text: []const u8) bool {
    return std.mem.trim(u8, text, " \t\r\n").len == 0;
}

fn contextOr(context: []const u8) []const u8 {
    return if (isBlank(context)) default_context else context;
}

/// The "id" of a JSON line, or null if the line is not a record.
fn recordId(arena: Allocator, line: []const u8) ?[]const u8 {
    if (isBlank(line)) return null;
    const record = std.json.parseFromSliceLeaky(struct { id: []const u8 }, arena, line, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    return record.id;
}

test recordId {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const id = recordId(arena.allocator(), "{\"id\":\"p012\",\"pattern\":\"say \\\"id\\\":\\\"p999\\\"\"}") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("p012", id);
    try std.testing.expect(recordId(arena.allocator(), "not json") == null);
}

test parse {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const patterns = try parse(arena.allocator(),
        \\{"id":"p001","context":"zig","pattern":"use \"quotes\"","ts":"2026-01-31"}
        \\not json
        \\{"id":"p002"}
        \\
    );
    try std.testing.expectEqual(1, patterns.len);
    try std.testing.expectEqualStrings("use \"quotes\"", patterns[0].pattern);
}
