const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try cli.write(io,
            \\Usage: lh review <subcommand> [args]
            \\
            \\Subcommands:
            \\  start [--issue <id>]          Start a new review
            \\  add <id> <perspective> <msg>  Add a finding
            \\  verdict <id> <approve|request-changes>  Set verdict
            \\  list                          List reviews
            \\  show <id>                     Show review details
            \\  diff <id>                     Show saved diff
            \\
        );
        return;
    }

    const sub: []const u8 = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, sub, "start")) {
        try start(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "add")) {
        try add(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "verdict")) {
        try verdict(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try listReviews(io);
    } else if (std.mem.eql(u8, sub, "show")) {
        try showReview(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "diff")) {
        try showDiff(allocator, io, rest);
    } else {
        cli.fail(io, "unknown review subcommand", .{});
    }
}

fn start(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const config_path = lh ++ "/config";

    // Parse --issue flag
    var issue_id: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--issue") and i + 1 < args.len) {
            issue_id = args[i + 1];
            i += 1;
        }
    }

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/review.lock");
    defer lk.release();

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    const id = cfg.next_review_id;
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id});

    // Create review directory
    const review_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}", .{ lh, id_str });
    defer allocator.free(review_dir);
    try Io.Dir.cwd().createDirPath(io, review_dir);

    // Save diff
    const diff_path = try std.fmt.allocPrint(allocator, "{s}/diff.patch", .{review_dir});
    defer allocator.free(diff_path);

    const diff_output = git.runOrFail(allocator, io, &.{ "diff", "local/main..HEAD" }) catch
        git.runOrFail(allocator, io, &.{"diff"}) catch "";
    defer if (diff_output.len > 0) allocator.free(diff_output);

    try Io.Dir.cwd().writeFile(io, .{ .sub_path = diff_path, .data = diff_output });

    // Update config
    cfg.next_review_id = id + 1;
    try config_mod.write(io, config_path, cfg);

    if (issue_id) |iid| {
        try cli.print(io, "Started review #{s} for issue #{s}\nDiff saved: {s}\n", .{ id_str, iid, diff_path });
    } else {
        try cli.print(io, "Started review #{s}\nDiff saved: {s}\n", .{ id_str, diff_path });
    }
}

fn add(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 3) cli.fail(io, "usage: lh review add <id> <perspective> <finding>", .{});

    const perspective: []const u8 = args[1];
    const finding: []const u8 = args[2];

    var id_buf: [3]u8 = undefined;
    const id_str = try parseReviewId(io, args[0], &id_buf);

    const lock_path = try std.fmt.allocPrint(allocator, "{s}/tmp/review-{s}.lock", .{ lh, id_str });
    defer allocator.free(lock_path);

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const file_path = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}/{s}.md", .{ lh, id_str, perspective });
    defer allocator.free(file_path);

    if (!files.exists(io, file_path)) {
        const header = try std.fmt.allocPrint(allocator, "---\nperspective: {s}\ndate: 2026-03-04\n---\n\n# {s} Review\n\n## Findings\n\n", .{ perspective, perspective });
        defer allocator.free(header);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = header });
    }

    const text = try std.fmt.allocPrint(allocator, "{s}\n\n", .{finding});
    defer allocator.free(text);
    try files.append(io, file_path, text);

    try cli.print(io, "Added finding to review #{s} ({s})\n", .{ id_str, perspective });
}

fn verdict(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 2) cli.fail(io, "usage: lh review verdict <id> <approve|request-changes>", .{});

    const verdict_str: []const u8 = args[1];

    var id_buf: [3]u8 = undefined;
    const id_str = try parseReviewId(io, args[0], &id_buf);

    const review_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}", .{ lh, id_str });
    defer allocator.free(review_dir);

    // Write summary.md
    const summary_path = try std.fmt.allocPrint(allocator, "{s}/summary.md", .{review_dir});
    defer allocator.free(summary_path);

    const summary = try std.fmt.allocPrint(allocator, "---\ndate: 2026-03-04\nverdict: {s}\n---\n\n# Review Summary #{s}\n\nVerdict: **{s}**\n", .{ verdict_str, id_str, verdict_str });
    defer allocator.free(summary);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = summary_path, .data = summary });

    // If approve, move to done/
    if (std.mem.eql(u8, verdict_str, "approve")) {
        const done_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/done/{s}", .{ lh, id_str });
        defer allocator.free(done_dir);
        try Io.Dir.rename(.cwd(), review_dir, .cwd(), done_dir, io);
    }

    try cli.print(io, "Verdict: {s} for review #{s}\n", .{ verdict_str, id_str });
}

fn listReviews(io: Io) !void {
    var dir = Io.Dir.cwd().openDir(io, lh ++ "/reviews/active", .{ .iterate = true }) catch {
        try cli.write(io, "No reviews.\n");
        return;
    };
    defer dir.close(io);

    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind == .directory) {
            try w.print("#{s}  active\n", .{entry.name});
        }
    }

    try w.flush();
}

fn showReview(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh review show <id>", .{});

    var id_buf: [3]u8 = undefined;
    const id_str = try parseReviewId(io, args[0], &id_buf);

    // Try summary first
    const summary_path = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}/summary.md", .{ lh, id_str });
    defer allocator.free(summary_path);

    if (try files.readOptional(io, allocator, summary_path, 65536)) |content| {
        defer allocator.free(content);
        try cli.write(io, content);
        return;
    }

    // Show individual review files
    const review_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}", .{ lh, id_str });
    defer allocator.free(review_dir);

    var dir = Io.Dir.cwd().openDir(io, review_dir, .{ .iterate = true }) catch
        cli.fail(io, "review not found", .{});
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file or std.mem.eql(u8, entry.name, "diff.patch")) continue;
        const content = dir.readFileAlloc(io, entry.name, allocator, .limited(65536)) catch continue;
        defer allocator.free(content);
        try cli.write(io, content);
        try cli.write(io, "\n");
    }
}

fn showDiff(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh review diff <id>", .{});

    var id_buf: [3]u8 = undefined;
    const id_str = try parseReviewId(io, args[0], &id_buf);

    const diff_path = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}/diff.patch", .{ lh, id_str });
    defer allocator.free(diff_path);

    const content = Io.Dir.cwd().readFileAlloc(io, diff_path, allocator, .limited(1048576)) catch
        cli.fail(io, "diff not found", .{});
    defer allocator.free(content);

    try cli.write(io, content);
}

fn parseReviewId(io: Io, arg: []const u8, buf: *[3]u8) ![]const u8 {
    const id_num = std.fmt.parseInt(u32, arg, 10) catch cli.fail(io, "invalid review id", .{});
    return std.fmt.bufPrint(buf, "{d:0>3}", .{id_num});
}
