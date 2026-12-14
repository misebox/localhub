const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const date = @import("../lib/date.zig");
const files = @import("../lib/files.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const patterns_path = lh ++ "/memory/patterns.jsonl";
const lock_path = lh ++ "/tmp/memory.lock";
const max_file_size = 16 << 20;

/// One line of patterns.jsonl.
const Record = struct {
    id: []const u8,
    context: []const u8,
    pattern: []const u8,
    ts: []const u8,
};

pub const usage =
    \\Usage: lh memory <subcommand> [args]
            \\
            \\Subcommands:
            \\  add <pattern> [--context <ctx>]  Record a pattern
            \\  search <query>                   Search patterns
            \\  list [--limit <n>]               List the oldest n patterns (default 20)
            \\  forget <pattern-id>              Delete a pattern
            \\
;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);

    const sub: []const u8 = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, sub, "add")) {
        try addPattern(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "search")) {
        try search(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try listPatterns(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "forget")) {
        try forget(allocator, io, rest);
    } else {
        cli.fail(io, "unknown memory subcommand: {s} (run `lh memory --help`)", .{sub});
    }
}

fn addPattern(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory add <pattern> [--context <ctx>]", .{});

    const pattern: []const u8 = args[0];
    if (std.mem.trim(u8, pattern, " \t\r\n").len == 0) cli.fail(io, "the pattern is empty", .{});

    var context: []const u8 = "general";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--context") and i + 1 < args.len) {
            context = args[i + 1];
            i += 1;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const content = try readPatterns(allocator, io);
    defer allocator.free(content);

    var max_id: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const id = recordId(allocator, line) orelse continue;
        defer allocator.free(id);
        if (!std.mem.startsWith(u8, id, "p")) continue;
        const num = std.fmt.parseInt(u32, id[1..], 10) catch continue;
        max_id = @max(max_id, num);
    }

    var id_buf: [16]u8 = undefined;
    const new_id = try std.fmt.bufPrint(&id_buf, "p{d:0>3}", .{max_id + 1});

    const record = try std.json.Stringify.valueAlloc(allocator, Record{
        .id = new_id,
        .context = context,
        .pattern = pattern,
        .ts = &date.today(allocator, io),
    }, .{});
    defer allocator.free(record);

    const separator = if (content.len > 0 and content[content.len - 1] != '\n') "\n" else "";
    const line = try std.mem.concat(allocator, u8, &.{ separator, record, "\n" });
    defer allocator.free(line);
    try files.appendOrCreate(io, patterns_path, line);

    try cli.print(io, "Added pattern {s}: {s} [{s}]\n", .{ new_id, pattern, context });
}

fn search(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory search <query>", .{});

    const query: []const u8 = args[0];

    const content = try readPatterns(allocator, io);
    defer allocator.free(content);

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

fn listPatterns(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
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

    const content = try readPatterns(allocator, io);
    defer allocator.free(content);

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

fn forget(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory forget <pattern-id>", .{});

    const target_id: []const u8 = args[0];

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const content = try readPatterns(allocator, io);
    defer allocator.free(content);

    // Rebuild the file without the target line; lines that cannot be parsed are kept.
    var new_content: std.ArrayList(u8) = .empty;
    defer new_content.deinit(allocator);

    var removed = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (recordId(allocator, line)) |id| {
            defer allocator.free(id);
            if (std.mem.eql(u8, id, target_id)) {
                removed = true;
                continue;
            }
        }
        try new_content.appendSlice(allocator, line);
        try new_content.append(allocator, '\n');
    }

    if (!removed) cli.fail(io, "pattern {s} not found", .{target_id});

    try files.writeAtomic(io, patterns_path, new_content.items);
    try cli.print(io, "Removed pattern {s}\n", .{target_id});
}

// --- helpers ---

fn readPatterns(allocator: std.mem.Allocator, io: Io) ![]u8 {
    return try files.readOptional(io, allocator, patterns_path, max_file_size) orelse try allocator.dupe(u8, "");
}

/// The "id" of a JSON line, or null if the line is not a record. Caller owns the result.
fn recordId(allocator: std.mem.Allocator, line: []const u8) ?[]u8 {
    if (std.mem.trim(u8, line, " \r").len == 0) return null;
    const parsed = std.json.parseFromSlice(struct { id: []const u8 }, allocator, line, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    defer parsed.deinit();
    return allocator.dupe(u8, parsed.value.id) catch null;
}

test recordId {
    const a = std.testing.allocator;
    const id = recordId(a, "{\"id\":\"p012\",\"pattern\":\"say \\\"id\\\":\\\"p999\\\"\"}") orelse return error.TestUnexpectedResult;
    defer a.free(id);
    try std.testing.expectEqualStrings("p012", id);
    try std.testing.expect(recordId(a, "not json") == null);
}
