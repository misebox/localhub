const std = @import("std");
const config_mod = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = args;
    const out = std.fs.File.stdout();

    const cfg = config_mod.read(allocator, lh ++ "/config") catch {
        try std.fs.File.stderr().writeAll("[lh] error: not a localhub project (run `lh init` first)\n");
        std.process.exit(1);
    };
    defer {
        var c = cfg;
        c.deinit(allocator);
    }

    var buf: [4096]u8 = undefined;
    var w = out.writer(&buf);

    // Header
    try w.interface.print("Repository: {s}\n", .{cfg.repository_name});

    // Current branch
    const branch = git.runOrFail(allocator, &.{ "branch", "--show-current" }) catch "unknown";
    defer if (!std.mem.eql(u8, branch, "unknown")) allocator.free(branch);
    try w.interface.print("Branch: {s}", .{std.mem.trim(u8, branch, "\n\r ")});
    try w.interface.print("\n", .{});

    // Count issues
    const open_count = countFiles(lh ++ "/issues/open");
    const blocked_count = countFiles(lh ++ "/issues/blocked");
    const closed_count = countFiles(lh ++ "/issues/closed");
    try w.interface.print("\nIssues: {d} open, {d} blocked, {d} closed\n", .{ open_count, blocked_count, closed_count });

    // Count reviews
    const active_count = countDirs(lh ++ "/reviews/active");
    const done_count = countDirs(lh ++ "/reviews/done");
    try w.interface.print("Reviews: {d} active, {d} done\n", .{ active_count, done_count });

    // Count memory patterns
    const pattern_count = countLines(allocator, lh ++ "/memory/patterns.jsonl");
    try w.interface.print("Memory: {d} patterns\n", .{pattern_count});

    // Open issues list
    if (open_count > 0) {
        try w.interface.print("\nOpen Issues:\n", .{});
        try listIssues(&w, lh ++ "/issues/open");
    }

    // Active reviews
    if (active_count > 0) {
        try w.interface.print("\nActive Reviews:\n", .{});
        try listReviewDirs(&w, lh ++ "/reviews/active");
    }

    try w.interface.flush();
}

fn countFiles(dir_path: []const u8) u32 {
    var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch return 0;
    defer dir.close();
    var count: u32 = 0;
    var iter = dir.iterate();
    while (iter.next() catch null) |entry| {
        if (entry.kind == .file) count += 1;
    }
    return count;
}

fn countDirs(dir_path: []const u8) u32 {
    var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch return 0;
    defer dir.close();
    var count: u32 = 0;
    var iter = dir.iterate();
    while (iter.next() catch null) |entry| {
        if (entry.kind == .directory) count += 1;
    }
    return count;
}

fn countLines(allocator: std.mem.Allocator, file_path: []const u8) u32 {
    const content = std.fs.cwd().readFileAlloc(allocator, file_path, 65536) catch return 0;
    defer allocator.free(content);
    if (content.len == 0) return 0;
    var count: u32 = 0;
    for (content) |c| {
        if (c == '\n') count += 1;
    }
    return count;
}

fn listIssues(w: anytype, dir_path: []const u8) !void {
    var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch return;
    defer dir.close();
    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
        const name = entry.name[0 .. entry.name.len - 3];
        const dash = std.mem.indexOfScalar(u8, name, '-') orelse continue;
        try w.interface.print("  #{s}  {s}\n", .{ name[0..dash], name[dash + 1 ..] });
    }
}

fn listReviewDirs(w: anytype, dir_path: []const u8) !void {
    var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch return;
    defer dir.close();
    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        if (entry.kind == .directory) {
            try w.interface.print("  #{s}\n", .{entry.name});
        }
    }
}
