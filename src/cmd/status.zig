const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const issue_cmd = @import("issue.zig");
const paths = @import("../lib/paths.zig");
const web = @import("web.zig");

const lh = paths.localhub_dir;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const parsed = try web.takeOptions(allocator, io, args);
    defer allocator.free(parsed.rest);
    if (parsed.rest.len > 0) cli.fail(io, "unknown argument: {s} (usage: lh status [--web])", .{parsed.rest[0]});
    if (parsed.options.web) return web.publish(allocator, io, .home, parsed.options.no_open);

    var cfg = config_mod.read(allocator, io, lh ++ "/config") catch
        cli.fail(io, "cannot read " ++ lh ++ "/config", .{});
    defer cfg.deinit(allocator);

    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;

    try w.print("Repository: {s}\n", .{cfg.repository_name});
    if (cfg.base_branch.len > 0) try w.print("Base branch: {s}\n", .{cfg.base_branch});

    // Current branch
    if (git.runOrFail(allocator, io, &.{ "branch", "--show-current" })) |branch| {
        defer allocator.free(branch);
        try w.print("Branch: {s}\n", .{std.mem.trim(u8, branch, "\n\r ")});
    } else |_| {
        try w.writeAll("Branch: unknown\n");
    }

    // Count issues
    const open_count = countEntries(io, lh ++ "/issues/open", .file);
    const blocked_count = countEntries(io, lh ++ "/issues/blocked", .file);
    const closed_count = countEntries(io, lh ++ "/issues/closed", .file);
    try w.print("\nIssues: {d} open, {d} blocked, {d} closed\n", .{ open_count, blocked_count, closed_count });

    // Count reviews
    const active_count = countEntries(io, lh ++ "/reviews/active", .directory);
    const done_count = countEntries(io, lh ++ "/reviews/done", .directory);
    try w.print("Reviews: {d} active, {d} done\n", .{ active_count, done_count });

    // Count memory patterns
    try w.print("Memory: {d} patterns\n", .{countLines(allocator, io, lh ++ "/memory/patterns.jsonl")});

    if (open_count + blocked_count > 0) {
        try w.writeAll("\nIssues:\n");
        try issue_cmd.listDir(allocator, io, w, lh ++ "/issues/open", "open");
        try issue_cmd.listDir(allocator, io, w, lh ++ "/issues/blocked", "blocked");
    }

    if (active_count > 0) {
        try w.writeAll("\nActive Reviews:\n");
        try listReviewDirs(io, w, lh ++ "/reviews/active");
    }

    try w.flush();
}

fn countEntries(io: Io, dir_path: []const u8, kind: Io.File.Kind) u32 {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return 0;
    defer dir.close(io);
    var count: u32 = 0;
    var iter = dir.iterate();
    while (iter.next(io) catch null) |entry| {
        if (entry.kind == kind) count += 1;
    }
    return count;
}

fn countLines(allocator: std.mem.Allocator, io: Io, file_path: []const u8) usize {
    // Same limit as lh memory; a smaller one made large files count as 0.
    const content = Io.Dir.cwd().readFileAlloc(io, file_path, allocator, .limited(16 << 20)) catch return 0;
    defer allocator.free(content);
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (std.mem.trim(u8, line, " \r").len > 0) count += 1;
    }
    return count;
}

fn listReviewDirs(io: Io, w: *Io.Writer, dir_path: []const u8) !void {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind == .directory) {
            try w.print("  #{s}\n", .{entry.name});
        }
    }
}
