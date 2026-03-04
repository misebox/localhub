const std = @import("std");
const config_mod = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try out_file().writeAll(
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
        try start(allocator, rest);
    } else if (std.mem.eql(u8, sub, "add")) {
        try add(allocator, rest);
    } else if (std.mem.eql(u8, sub, "verdict")) {
        try verdict(allocator, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try listReviews(allocator);
    } else if (std.mem.eql(u8, sub, "show")) {
        try showReview(allocator, rest);
    } else if (std.mem.eql(u8, sub, "diff")) {
        try showDiff(allocator, rest);
    } else {
        try err_file().writeAll("[lh] error: unknown review subcommand\n");
        std.process.exit(1);
    }
}

fn start(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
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

    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/review.lock");
    defer lk.release();

    var cfg = try config_mod.read(allocator, config_path);
    defer cfg.deinit(allocator);

    const id = cfg.next_review_id;
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id});

    // Create review directory
    const review_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}", .{ lh, id_str });
    defer allocator.free(review_dir);
    try std.fs.cwd().makePath(review_dir);

    // Save diff
    const diff_path = try std.fmt.allocPrint(allocator, "{s}/diff.patch", .{review_dir});
    defer allocator.free(diff_path);

    const diff_output = git.runOrFail(allocator, &.{ "diff", "local/main..HEAD" }) catch
        git.runOrFail(allocator, &.{"diff"}) catch "";
    defer if (diff_output.len > 0) allocator.free(diff_output);

    try std.fs.cwd().writeFile(.{ .sub_path = diff_path, .data = diff_output });

    // Update config
    cfg.next_review_id = id + 1;
    try config_mod.write(config_path, cfg);

    // Output
    var buf: [512]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Started review #{s}", .{id_str});
    if (issue_id) |iid| {
        try w.interface.print(" for issue #{s}", .{iid});
    }
    try w.interface.print("\nDiff saved: {s}\n", .{diff_path});
    try w.interface.flush();
}

fn add(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 3) {
        try err_file().writeAll("[lh] error: usage: lh review add <id> <perspective> <finding>\n");
        std.process.exit(1);
    }

    const review_id: []const u8 = args[0];
    const perspective: []const u8 = args[1];
    const finding: []const u8 = args[2];

    const id_num = std.fmt.parseInt(u32, review_id, 10) catch {
        try err_file().writeAll("[lh] error: invalid review id\n");
        std.process.exit(1);
    };
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num});

    const lock_path = try std.fmt.allocPrint(allocator, "{s}/tmp/review-{s}.lock", .{ lh, id_str });
    defer allocator.free(lock_path);

    var lk = try lock_mod.Lock.acquire(lock_path);
    defer lk.release();

    const file_path = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}/{s}.md", .{ lh, id_str, perspective });
    defer allocator.free(file_path);

    // Open or create the file
    const file = std.fs.cwd().openFile(file_path, .{ .mode = .read_write }) catch blk: {
        // Create new file with header
        const new_file = try std.fs.cwd().createFile(file_path, .{});
        var hdr_buf: [256]u8 = undefined;
        var hw = new_file.writer(&hdr_buf);
        hw.interface.print("---\nperspective: {s}\ndate: 2026-03-04\n---\n\n# {s} Review\n\n## Findings\n\n", .{ perspective, perspective }) catch {};
        hw.interface.flush() catch {};
        break :blk new_file;
    };
    defer file.close();

    try file.seekFromEnd(0);
    var wbuf: [1024]u8 = undefined;
    var fw = file.writer(&wbuf);
    try fw.interface.print("{s}\n\n", .{finding});
    try fw.interface.flush();

    var buf: [256]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Added finding to review #{s} ({s})\n", .{ id_str, perspective });
    try w.interface.flush();
}

fn verdict(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 2) {
        try err_file().writeAll("[lh] error: usage: lh review verdict <id> <approve|request-changes>\n");
        std.process.exit(1);
    }

    const review_id: []const u8 = args[0];
    const verdict_str: []const u8 = args[1];

    const id_num = std.fmt.parseInt(u32, review_id, 10) catch {
        try err_file().writeAll("[lh] error: invalid review id\n");
        std.process.exit(1);
    };
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num});

    const review_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}", .{ lh, id_str });
    defer allocator.free(review_dir);

    // Write summary.md
    const summary_path = try std.fmt.allocPrint(allocator, "{s}/summary.md", .{review_dir});
    defer allocator.free(summary_path);

    const summary_file = try std.fs.cwd().createFile(summary_path, .{});
    defer summary_file.close();
    var sbuf: [1024]u8 = undefined;
    var sw = summary_file.writer(&sbuf);
    try sw.interface.print("---\ndate: 2026-03-04\nverdict: {s}\n---\n\n# Review Summary #{s}\n\nVerdict: **{s}**\n", .{ verdict_str, id_str, verdict_str });
    try sw.interface.flush();

    // If approve, move to done/
    if (std.mem.eql(u8, verdict_str, "approve")) {
        const done_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/done/{s}", .{ lh, id_str });
        defer allocator.free(done_dir);
        try std.fs.cwd().rename(review_dir, done_dir);
    }

    var buf: [256]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Verdict: {s} for review #{s}\n", .{ verdict_str, id_str });
    try w.interface.flush();
}

fn listReviews(allocator: std.mem.Allocator) !void {
    _ = allocator;
    var buf: [4096]u8 = undefined;
    var w = out_file().writer(&buf);

    // Active reviews
    var dir = std.fs.cwd().openDir(lh ++ "/reviews/active", .{ .iterate = true }) catch {
        try w.interface.print("No reviews.\n", .{});
        try w.interface.flush();
        return;
    };
    defer dir.close();

    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        if (entry.kind == .directory) {
            try w.interface.print("#{s}  active\n", .{entry.name});
        }
    }

    try w.interface.flush();
}

fn showReview(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh review show <id>\n");
        std.process.exit(1);
    }

    const id_num = std.fmt.parseInt(u32, args[0], 10) catch {
        try err_file().writeAll("[lh] error: invalid review id\n");
        std.process.exit(1);
    };
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num});

    // Try summary first
    const summary_path = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}/summary.md", .{ lh, id_str });
    defer allocator.free(summary_path);

    if (std.fs.cwd().readFileAlloc(allocator, summary_path, 65536)) |content| {
        defer allocator.free(content);
        try out_file().writeAll(content);
        return;
    } else |_| {}

    // Show individual review files
    const review_dir = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}", .{ lh, id_str });
    defer allocator.free(review_dir);

    var dir = std.fs.cwd().openDir(review_dir, .{ .iterate = true }) catch {
        try err_file().writeAll("[lh] error: review not found\n");
        std.process.exit(1);
    };
    defer dir.close();

    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        if (entry.kind != .file or std.mem.eql(u8, entry.name, "diff.patch")) continue;
        const fpath = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ review_dir, entry.name });
        defer allocator.free(fpath);
        const content = std.fs.cwd().readFileAlloc(allocator, fpath, 65536) catch continue;
        defer allocator.free(content);
        try out_file().writeAll(content);
        try out_file().writeAll("\n");
    }
}

fn showDiff(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh review diff <id>\n");
        std.process.exit(1);
    }

    const id_num = std.fmt.parseInt(u32, args[0], 10) catch {
        try err_file().writeAll("[lh] error: invalid review id\n");
        std.process.exit(1);
    };
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num});

    const diff_path = try std.fmt.allocPrint(allocator, "{s}/reviews/active/{s}/diff.patch", .{ lh, id_str });
    defer allocator.free(diff_path);

    const content = std.fs.cwd().readFileAlloc(allocator, diff_path, 1048576) catch {
        try err_file().writeAll("[lh] error: diff not found\n");
        std.process.exit(1);
    };
    defer allocator.free(content);

    try out_file().writeAll(content);
}
