const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const files = @import("../lib/files.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const patterns_path = lh ++ "/memory/patterns.jsonl";

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try cli.write(io,
            \\Usage: lh memory <subcommand> [args]
            \\
            \\Subcommands:
            \\  add <pattern> [--context <ctx>]  Record a pattern
            \\  search <query>                   Search patterns
            \\  list [--limit <n>]               List recent patterns
            \\  forget <pattern-id>              Delete a pattern
            \\
        );
        return;
    }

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
        cli.fail(io, "unknown memory subcommand", .{});
    }
}

fn addPattern(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory add <pattern> [--context <ctx>]", .{});

    const pattern: []const u8 = args[0];

    // Parse --context
    var context: []const u8 = "general";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--context") and i + 1 < args.len) {
            context = args[i + 1];
            i += 1;
        }
    }

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/memory.lock");
    defer lk.release();

    // Generate next pattern ID
    const content = try files.readOptional(io, allocator, patterns_path, 65536) orelse try allocator.dupe(u8, "");
    defer allocator.free(content);

    var max_id: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        // Find "id":"pNNN" pattern
        if (std.mem.find(u8, line, "\"id\":\"p")) |pos| {
            const start = pos + 7; // after "id":"p
            if (std.mem.findScalarPos(u8, line, start, '"')) |end| {
                const num = std.fmt.parseInt(u32, line[start..end], 10) catch continue;
                if (num > max_id) max_id = num;
            }
        }
    }

    const new_id = max_id + 1;

    const record = try std.fmt.allocPrint(allocator, "{{\"id\":\"p{d:0>3}\",\"context\":\"{s}\",\"pattern\":\"{s}\",\"ts\":\"2026-03-04\"}}\n", .{ new_id, context, pattern });
    defer allocator.free(record);
    try files.append(io, patterns_path, record);

    try cli.print(io, "Added pattern p{d:0>3}: {s} [{s}]\n", .{ new_id, pattern, context });
}

fn search(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory search <query>", .{});

    const query: []const u8 = args[0];

    const content = try files.readOptional(io, allocator, patterns_path, 65536) orelse {
        try cli.write(io, "No patterns found.\n");
        return;
    };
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
            limit = std.fmt.parseInt(u32, args[i + 1], 10) catch 20;
            i += 1;
        }
    }

    const content = try files.readOptional(io, allocator, patterns_path, 65536) orelse {
        try cli.write(io, "No patterns.\n");
        return;
    };
    defer allocator.free(content);

    if (content.len == 0) {
        try cli.write(io, "No patterns.\n");
        return;
    }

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

    try w.flush();
}

fn forget(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh memory forget <pattern-id>", .{});

    const target_id: []const u8 = args[0];

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/memory.lock");
    defer lk.release();

    const content = try files.readOptional(io, allocator, patterns_path, 65536) orelse return;
    defer allocator.free(content);

    // Rebuild file without the target line
    var new_content: std.ArrayList(u8) = .empty;
    defer new_content.deinit(allocator);

    const search_str = try std.fmt.allocPrint(allocator, "\"id\":\"{s}\"", .{target_id});
    defer allocator.free(search_str);

    var removed = false;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.find(u8, line, search_str) != null) {
            removed = true;
            continue;
        }
        try new_content.appendSlice(allocator, line);
        try new_content.append(allocator, '\n');
    }

    try Io.Dir.cwd().writeFile(io, .{ .sub_path = patterns_path, .data = new_content.items });

    if (removed) {
        try cli.print(io, "Removed pattern {s}\n", .{target_id});
    } else {
        cli.fail(io, "pattern not found", .{});
    }
}
