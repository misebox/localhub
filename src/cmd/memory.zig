const std = @import("std");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const patterns_path = lh ++ "/memory/patterns.jsonl";
const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try out_file().writeAll(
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
        try addPattern(allocator, rest);
    } else if (std.mem.eql(u8, sub, "search")) {
        try search(allocator, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try listPatterns(allocator, rest);
    } else if (std.mem.eql(u8, sub, "forget")) {
        try forget(allocator, rest);
    } else {
        try err_file().writeAll("[lh] error: unknown memory subcommand\n");
        std.process.exit(1);
    }
}

fn addPattern(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh memory add <pattern> [--context <ctx>]\n");
        std.process.exit(1);
    }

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

    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/memory.lock");
    defer lk.release();

    // Generate next pattern ID
    const content = std.fs.cwd().readFileAlloc(allocator, patterns_path, 65536) catch "";
    defer if (content.len > 0) allocator.free(content);

    var max_id: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        // Find "id":"pNNN" pattern
        if (std.mem.indexOf(u8, line, "\"id\":\"p")) |pos| {
            const start = pos + 7; // after "id":"p
            if (std.mem.indexOfScalarPos(u8, line, start, '"')) |end| {
                const num = std.fmt.parseInt(u32, line[start..end], 10) catch continue;
                if (num > max_id) max_id = num;
            }
        }
    }

    const new_id = max_id + 1;

    // Append to file
    const file = try std.fs.cwd().openFile(patterns_path, .{ .mode = .read_write });
    defer file.close();
    try file.seekFromEnd(0);

    var buf: [1024]u8 = undefined;
    var w = file.writer(&buf);
    try w.interface.print("{{\"id\":\"p{d:0>3}\",\"context\":\"{s}\",\"pattern\":\"{s}\",\"ts\":\"2026-03-04\"}}\n", .{ new_id, context, pattern });
    try w.interface.flush();

    var out_buf: [256]u8 = undefined;
    var ow = out_file().writer(&out_buf);
    try ow.interface.print("Added pattern p{d:0>3}: {s} [{s}]\n", .{ new_id, pattern, context });
    try ow.interface.flush();
}

fn search(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh memory search <query>\n");
        std.process.exit(1);
    }

    const query: []const u8 = args[0];

    const content = std.fs.cwd().readFileAlloc(allocator, patterns_path, 65536) catch {
        try out_file().writeAll("No patterns found.\n");
        return;
    };
    defer allocator.free(content);

    var buf: [4096]u8 = undefined;
    var w = out_file().writer(&buf);
    var found = false;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.ascii.indexOfIgnoreCase(line, query) != null) {
            try w.interface.print("{s}\n", .{line});
            found = true;
        }
    }

    if (!found) {
        try w.interface.print("No matching patterns.\n", .{});
    }

    try w.interface.flush();
}

fn listPatterns(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    var limit: u32 = 20;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--limit") and i + 1 < args.len) {
            limit = std.fmt.parseInt(u32, args[i + 1], 10) catch 20;
            i += 1;
        }
    }

    const content = std.fs.cwd().readFileAlloc(allocator, patterns_path, 65536) catch {
        try out_file().writeAll("No patterns.\n");
        return;
    };
    defer allocator.free(content);

    if (content.len == 0) {
        try out_file().writeAll("No patterns.\n");
        return;
    }

    var buf: [4096]u8 = undefined;
    var w = out_file().writer(&buf);
    var count: u32 = 0;

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (count >= limit) break;
        try w.interface.print("{s}\n", .{line});
        count += 1;
    }

    try w.interface.flush();
}

fn forget(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh memory forget <pattern-id>\n");
        std.process.exit(1);
    }

    const target_id: []const u8 = args[0];

    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/memory.lock");
    defer lk.release();

    const content = std.fs.cwd().readFileAlloc(allocator, patterns_path, 65536) catch return;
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
        if (std.mem.indexOf(u8, line, search_str) != null) {
            removed = true;
            continue;
        }
        try new_content.appendSlice(allocator, line);
        try new_content.append(allocator, '\n');
    }

    try std.fs.cwd().writeFile(.{ .sub_path = patterns_path, .data = new_content.items });

    if (removed) {
        var buf: [128]u8 = undefined;
        var w = out_file().writer(&buf);
        try w.interface.print("Removed pattern {s}\n", .{target_id});
        try w.interface.flush();
    } else {
        try err_file().writeAll("[lh] error: pattern not found\n");
    }
}
