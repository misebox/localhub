const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len > 0) cli.fail(io, "unknown argument: {s} (usage: lh status)", .{args[0]});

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

    if (open_count > 0) {
        try w.writeAll("\nOpen Issues:\n");
        try listIssues(io, w, lh ++ "/issues/open");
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
    const content = Io.Dir.cwd().readFileAlloc(io, file_path, allocator, .limited(65536)) catch return 0;
    defer allocator.free(content);
    return std.mem.countScalar(u8, content, '\n');
}

fn listIssues(io: Io, w: *Io.Writer, dir_path: []const u8) !void {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
        const name = entry.name[0 .. entry.name.len - 3];
        const dash = std.mem.findScalar(u8, name, '-') orelse continue;
        try w.print("  #{s}  {s}\n", .{ name[0..dash], name[dash + 1 ..] });
    }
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
