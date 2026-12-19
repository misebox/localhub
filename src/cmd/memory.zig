const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const patterns = @import("../lib/patterns.zig");

pub const usage =
    \\Usage: lh memory <subcommand> [args]
    \\
    \\Subcommands:
    \\  add <pattern> [--context <ctx>]  Record a pattern
    \\  edit <pattern-id> [--pattern <text>] [--context <ctx>]
    \\                                   Change the text or the context of a pattern
    \\  search <query>                   Search patterns
    \\  list [--limit <n>]               List the oldest n patterns (default 20)
    \\  forget <pattern-id>              Delete a pattern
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
    if (args.len == 0) cli.fail(io, "usage: lh memory search <query>", .{});

    const query: []const u8 = args[0];
    const content = try patterns.read(arena, io);

    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;
    var found = false;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.ascii.findIgnoreCase(line, query) != null) {
            try w.print("{s}\n", .{line});
            found = true;
        }
    }

    if (!found) try w.writeAll("No matching patterns.\n");
    try w.flush();
}

fn listPatterns(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    var limit: u32 = 20;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--limit") and i + 1 < args.len) {
            limit = std.fmt.parseInt(u32, args[i + 1], 10) catch cli.fail(io, "invalid --limit: {s}", .{args[i + 1]});
            i += 1;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }

    const content = try patterns.read(arena, io);

    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;
    var count: u32 = 0;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (count >= limit) break;
        try w.print("{s}\n", .{line});
        count += 1;
    }

    if (count == 0) try w.writeAll("No patterns.\n");
    try w.flush();
}

/// The number of patterns and the newest `limit` of them, as `list` writes them.
pub fn writeNewest(w: *Io.Writer, content: []const u8, limit: usize) !void {
    var total: usize = 0;
    var counting = std.mem.splitScalar(u8, content, '\n');
    while (counting.next()) |line| total += @intFromBool(line.len > 0);
    if (total == 0) return w.writeAll("No patterns. Add one with `lh memory add <pattern>`.\n");

    const skipped = total -| limit;
    try w.print("{d} patterns, the newest {d}:\n", .{ total, total - skipped });
    var index: usize = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (index >= skipped) try w.print("{s}\n", .{line});
        index += 1;
    }
    try w.writeAll("List them with `lh memory list`, search with `lh memory search <query>`.\n");
}

test writeNewest {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeNewest(&out.writer, "a\n\nb\nc\n", 2);
    try std.testing.expectEqualStrings(
        "3 patterns, the newest 2:\nb\nc\nList them with `lh memory list`, search with `lh memory search <query>`.\n",
        out.written(),
    );
    out.clearRetainingCapacity();
    try writeNewest(&out.writer, "\n", 2);
    try std.testing.expectEqualStrings("No patterns. Add one with `lh memory add <pattern>`.\n", out.written());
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
