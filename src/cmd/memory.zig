const std = @import("std");
const Io = std.Io;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const json = @import("../lib/json.zig");
const patterns = @import("../lib/patterns.zig");
const project = @import("../api/project.zig");

pub const usage =
    \\Usage: lh memory <subcommand> [args]
    \\
    \\Subcommands:
    \\  add <pattern> [--context <ctx>]  Record a pattern
    \\  edit <pattern-id> [--pattern <text>] [--context <ctx>]
    \\                                   Change the text or the context of a pattern
    \\  search <query> [--json]          Search the patterns and their contexts
    \\  list [--limit <n>] [--json]      List the oldest n patterns (default 20)
    \\  forget <pattern-id>              Delete a pattern
    \\
    \\Each pattern is one line: its id, [context] and text. --json prints
    \\{"patterns":[...]} as GET /api/patterns of `lh serve` does.
    \\
;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);

    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const sub: []const u8 = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, sub, "add")) {
        try addPattern(arena, io, rest);
    } else if (std.mem.eql(u8, sub, "edit")) {
        try editPattern(arena, io, rest);
    } else if (std.mem.eql(u8, sub, "search")) {
        try search(arena, io, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try listPatterns(arena, io, rest);
    } else if (std.mem.eql(u8, sub, "forget")) {
        try forget(arena, io, rest);
    } else {
        cli.fail(io, "unknown memory subcommand: {s} (run `lh memory --help`)", .{sub});
    }
}

fn addPattern(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory add <pattern> [--context <ctx>]", .{});

    const pattern: []const u8 = args[0];
    var context: []const u8 = patterns.default_context;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--context") and i + 1 < args.len) {
            context = args[i + 1];
            i += 1;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }

    const id = patterns.add(arena, io, pattern, context) catch |err| return refused(io, err, "");
    try cli.print(io, "Added pattern {s}: {s} [{s}]\n", .{ id, pattern, context });
}

fn editPattern(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const usage_line = "usage: lh memory edit <pattern-id> [--pattern <text>] [--context <ctx>]";
    if (args.len == 0) cli.fail(io, usage_line, .{});

    const id: []const u8 = args[0];
    var change: patterns.Change = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const has_value = i + 1 < args.len;
        if (std.mem.eql(u8, args[i], "--pattern") and has_value) {
            change.pattern = args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--context") and has_value) {
            change.context = args[i + 1];
            i += 1;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }
    if (change.pattern == null and change.context == null) cli.fail(io, usage_line, .{});

    const pattern = patterns.edit(arena, io, id, change) catch |err| return refused(io, err, id);
    try cli.print(io, "Edited pattern {s}: {s} [{s}]\n", .{ pattern.id, pattern.pattern, pattern.context });
}

fn search(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const usage_line = "usage: lh memory search <query> [--json]";
    var query: ?[]const u8 = null;
    var is_json = false;
    for (args) |arg| {
        if (args_mod.isFlag(arg, "--json")) {
            is_json = true;
        } else if (query == null and !args_mod.isOption(arg)) {
            query = arg;
        } else {
            cli.fail(io, "unknown argument: {s} ({s})", .{ arg, usage_line });
        }
    }
    const text = query orelse cli.fail(io, usage_line, .{});

    var found: std.ArrayList(patterns.Pattern) = .empty;
    for (try patterns.parse(arena, try patterns.read(arena, io))) |pattern| {
        const is_match = std.ascii.findIgnoreCase(pattern.pattern, text) != null or
            std.ascii.findIgnoreCase(pattern.context, text) != null;
        if (is_match) try found.append(arena, pattern);
    }
    try print(arena, io, found.items, is_json, "No matching patterns.\n");
}

fn listPatterns(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    var limit: usize = 20;
    var is_json = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (args_mod.isFlag(args[i], "--limit") and i + 1 < args.len) {
            limit = std.fmt.parseInt(usize, args[i + 1], 10) catch cli.fail(io, "invalid --limit: {s}", .{args[i + 1]});
            i += 1;
        } else if (args_mod.isFlag(args[i], "--json")) {
            is_json = true;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }

    const found = try patterns.parse(arena, try patterns.read(arena, io));
    try print(arena, io, found[0..@min(limit, found.len)], is_json, "No patterns.\n");
}

/// Prints `found` for people, or as the JSON of GET /api/patterns.
fn print(arena: std.mem.Allocator, io: Io, found: []const patterns.Pattern, is_json: bool, none: []const u8) !void {
    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;
    if (is_json) {
        try json.write(w, try project.viewPatterns(arena, found));
        try w.writeByte('\n');
    } else if (found.len == 0) {
        try w.writeAll(none);
    } else {
        try writePatterns(w, found);
    }
    try w.flush();
}

/// One pattern a line, the texts lined up: "p001 [web] Solid 2 has no classList".
pub fn writePatterns(w: *Io.Writer, found: []const patterns.Pattern) !void {
    var width: usize = 0;
    for (found) |pattern| width = @max(width, pattern.context.len);
    for (found) |pattern| {
        try w.print("{s} [{s}] ", .{ pattern.id, pattern.context });
        try w.splatByteAll(' ', width - pattern.context.len);
        try w.print("{s}\n", .{pattern.pattern});
    }
}

test writePatterns {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writePatterns(&out.writer, &.{
        .{ .id = "p001", .context = "web", .pattern = "Solid 2 has no classList", .ts = "2026-12-01" },
        .{ .id = "p002", .context = "zig", .pattern = "use \"quotes\"", .ts = "2026-12-02" },
        .{ .id = "p003", .context = "general", .pattern = "Run fmt", .ts = "2026-12-03" },
    });
    try std.testing.expectEqualStrings(
        \\p001 [web]     Solid 2 has no classList
        \\p002 [zig]     use "quotes"
        \\p003 [general] Run fmt
        \\
    , out.written());
}

/// The number of patterns and the newest `limit` of them, as `list` writes them.
pub fn writeNewest(w: *Io.Writer, found: []const patterns.Pattern, limit: usize) !void {
    if (found.len == 0) return w.writeAll("No patterns. Add one with `lh memory add <pattern>`.\n");
    const newest = found[found.len -| limit..];
    try w.print("{d} patterns, the newest {d}:\n", .{ found.len, newest.len });
    try writePatterns(w, newest);
    try w.writeAll("List them with `lh memory list`, search with `lh memory search <query>`.\n");
}

/// What `writeNewest` writes, as `{"total": 12, "patterns": [...]}` with the patterns of GET /api/patterns.
pub fn viewNewest(arena: std.mem.Allocator, found: []const patterns.Pattern, limit: usize) !struct { total: usize, patterns: []const project.PatternView } {
    return .{ .total = found.len, .patterns = (try project.viewPatterns(arena, found[found.len -| limit..])).patterns };
}

test writeNewest {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeNewest(&out.writer, &.{
        .{ .id = "p001", .context = "zig", .pattern = "a", .ts = "" },
        .{ .id = "p002", .context = "zig", .pattern = "b", .ts = "" },
        .{ .id = "p003", .context = "web", .pattern = "c", .ts = "" },
    }, 2);
    try std.testing.expectEqualStrings(
        "3 patterns, the newest 2:\np002 [zig] b\np003 [web] c\nList them with `lh memory list`, search with `lh memory search <query>`.\n",
        out.written(),
    );
    out.clearRetainingCapacity();
    try writeNewest(&out.writer, &.{}, 2);
    try std.testing.expectEqualStrings("No patterns. Add one with `lh memory add <pattern>`.\n", out.written());
}

test viewNewest {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found: []const patterns.Pattern = &.{
        .{ .id = "p001", .context = "zig", .pattern = "a", .ts = "2026-12-01" },
        .{ .id = "p002", .context = "web", .pattern = "b", .ts = "2026-12-02" },
    };
    try std.testing.expectEqualStrings(
        \\{"total":2,"patterns":[{"id":"p002","context":"web","pattern":"b","addedOn":"2026-12-02"}]}
    , try json.text(arena.allocator(), try viewNewest(arena.allocator(), found, 1)));
}

test "--json is the JSON of GET /api/patterns" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const found: []const patterns.Pattern = &.{.{ .id = "p001", .context = "web", .pattern = "x", .ts = "2026-12-01" }};
    try json.write(&out.writer, try project.viewPatterns(arena.allocator(), found));
    try std.testing.expectEqualStrings(
        \\{"patterns":[{"id":"p001","context":"web","pattern":"x","addedOn":"2026-12-01"}]}
    , out.written());
}

fn forget(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory forget <pattern-id>", .{});

    const id: []const u8 = args[0];
    patterns.forget(arena, io, id) catch |err| return refused(io, err, id);
    try cli.print(io, "Removed pattern {s}\n", .{id});
}

/// Ends the process on a refused change; gives back any other error.
fn refused(io: Io, err: anyerror, id: []const u8) anyerror {
    return switch (err) {
        error.EmptyPattern => cli.fail(io, "the pattern is empty", .{}),
        error.PatternNotFound => cli.fail(io, "pattern {s} not found", .{id}),
        else => err,
    };
}
