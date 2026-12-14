const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const date = @import("../lib/date.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const ids = @import("../lib/ids.zig");
const issues = @import("../lib/issues.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const active_dir = lh ++ "/reviews/active";
const done_dir = lh ++ "/reviews/done";
const verdicts = [_][]const u8{ "approve", "request-changes" };

pub const usage =
    \\Usage: lh review <subcommand> [args]
            \\
            \\Subcommands:
            \\  start [--issue <id>] [--include-untracked]
            \\                                Start a new review: save the diff since the base
            \\                                branch. --include-untracked adds new files that
            \\                                git does not track yet
            \\  add <id> <perspective> <msg>  Add a finding (perspective: letters, digits, - or _)
            \\  verdict <id> <approve|request-changes>  Set verdict; approve finishes the review
            \\  cancel <id>                   Finish an open review without a verdict
            \\  list                          List reviews
            \\  show <id>                     Show review details
            \\  diff <id>                     Show saved diff
            \\
;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);

    const sub: []const u8 = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, sub, "start")) {
        try start(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "add")) {
        try add(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "verdict")) {
        try verdict(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "cancel")) {
        try cancel(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try listReviews(allocator, io);
    } else if (std.mem.eql(u8, sub, "show")) {
        try showReview(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "diff")) {
        try showDiff(allocator, io, rest);
    } else {
        cli.fail(io, "unknown review subcommand: {s} (run `lh review --help`)", .{sub});
    }
}

fn start(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const config_path = lh ++ "/config";

    var issue_id: ?[]const u8 = null;
    var include_untracked = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--issue") and i + 1 < args.len) {
            issue_id = args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--include-untracked")) {
            include_untracked = true;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/review.lock");
    defer lk.release();
    // lh issue create and lh config set rewrite the same file.
    var config_lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer config_lk.release();

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    // The issue records the branch it started from; otherwise use the project's base branch.
    var issue_content: ?[]u8 = null;
    defer if (issue_content) |c| allocator.free(c);
    if (issue_id) |iid| {
        const path = issues.find(allocator, io, iid) catch cli.fail(io, "invalid issue id: {s}", .{iid}) orelse
            cli.fail(io, "issue #{s} not found", .{iid});
        defer allocator.free(path);
        issue_content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    }
    // "base:" stays empty until `lh issue start`.
    const recorded = if (issue_content) |c| issues.frontmatterField(c, "base") orelse "" else "";
    const issue_base: ?[]const u8 = if (recorded.len > 0) recorded else null;
    const base = issue_base orelse try issues.defaultBase(allocator, io, cfg.base_branch) orelse
        cli.fail(io, "no base branch: run `lh config set base_branch <branch>`", .{});
    if (!try git.isValidBranchName(allocator, io, base)) cli.fail(io, "invalid base branch: {s}", .{base});

    const merge_base_out = git.runOrFail(allocator, io, &.{ "merge-base", base, "HEAD" }) catch
        cli.fail(io, "cannot find a common commit of {s} and HEAD", .{base});
    defer allocator.free(merge_base_out);
    const merge_base = std.mem.trim(u8, merge_base_out, " \r\n");

    // Committed and uncommitted changes to tracked files since the branch left base.
    const tracked_diff = try git.runOrFail(allocator, io, &.{ "diff", merge_base });
    defer allocator.free(tracked_diff);
    const untracked = git.runOrFail(allocator, io, &.{ "ls-files", "--others", "--exclude-standard", "--full-name", ":/" }) catch
        try allocator.dupe(u8, "");
    defer allocator.free(untracked);
    const diff_output = if (include_untracked)
        try withUntracked(allocator, io, tracked_diff, untracked)
    else
        try allocator.dupe(u8, tracked_diff);
    defer allocator.free(diff_output);

    const id = cfg.next_review_id;
    var id_buf: ids.Buf = undefined;
    const id_str = ids.format(&id_buf, id);

    const review_dir = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ active_dir, id_str });
    defer allocator.free(review_dir);
    const done_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ done_dir, id_str });
    defer allocator.free(done_path);

    // Never reuse an existing review directory.
    if (files.exists(io, done_path)) cli.fail(io, "{s} already exists; set a free id with `lh config set next_review_id <n>`", .{done_path});
    Io.Dir.cwd().createDir(io, review_dir, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => cli.fail(io, "{s} already exists; set a free id with `lh config set next_review_id <n>`", .{review_dir}),
        else => return err,
    };

    const diff_path = try std.fmt.allocPrint(allocator, "{s}/diff.patch", .{review_dir});
    defer allocator.free(diff_path);

    try Io.Dir.cwd().writeFile(io, .{ .sub_path = diff_path, .data = diff_output });

    cfg.next_review_id = id + 1;
    try config_mod.write(io, config_path, cfg);

    if (issue_id) |iid| {
        try cli.print(io, "Started review #{s} for issue #{s}\n", .{ id_str, iid });
    } else {
        try cli.print(io, "Started review #{s}\n", .{id_str});
    }
    try cli.print(io, "Diff saved: {s} (changes since {s})\n", .{ diff_path, base });
    if (diff_output.len == 0) cli.warn(io, "the diff is empty", .{});

    if (untracked.len > 0) {
        if (include_untracked) {
            try cli.write(io, "Included untracked files:\n");
        } else {
            try cli.write(io, "Not in the diff (untracked; `git add` them, or pass --include-untracked):\n");
        }
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, untracked, "\n"), '\n');
        while (it.next()) |path| try cli.print(io, "  {s}\n", .{path});
    }
}

/// `diff` followed by a "new file" diff for each path in `untracked` (one per
/// line, relative to the top of the working tree). Caller owns the result.
fn withUntracked(allocator: std.mem.Allocator, io: Io, diff: []const u8, untracked: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, diff);
    if (untracked.len == 0) return out.toOwnedSlice(allocator);

    const top_out = try git.runOrFail(allocator, io, &.{ "rev-parse", "--show-toplevel" });
    defer allocator.free(top_out);
    const top = std.mem.trim(u8, top_out, " \r\n");

    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, untracked, "\n"), '\n');
    while (it.next()) |path| {
        // Exit status 1 means "differs", which is always the case here.
        var r = try git.run(allocator, io, &.{ "-C", top, "diff", "--no-index", "--binary", "--", "/dev/null", path });
        defer r.deinit(allocator);
        if (r.exit_code > 1) cli.fail(io, "git diff of {s} failed: {s}", .{ path, std.mem.trim(u8, r.stderr, " \r\n") });
        try out.appendSlice(allocator, r.stdout);
    }
    return out.toOwnedSlice(allocator);
}

fn cancel(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len != 1) cli.fail(io, "usage: lh review cancel <id>", .{});
    var id_buf: ids.Buf = undefined;
    const id_str = ids.normalize(&id_buf, args[0]) catch cli.fail(io, "invalid review id: {s}", .{args[0]});

    const lock_path = try std.fmt.allocPrint(allocator, "{s}/tmp/review-{s}.lock", .{ lh, id_str });
    defer allocator.free(lock_path);
    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const review_dir = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ active_dir, id_str });
    defer allocator.free(review_dir);
    if (!files.exists(io, review_dir)) cli.fail(io, "active review #{s} not found", .{id_str});
    const done_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ done_dir, id_str });
    defer allocator.free(done_path);
    if (files.exists(io, done_path)) cli.fail(io, "{s} already exists", .{done_path});

    const summary_path = try std.fmt.allocPrint(allocator, "{s}/summary.md", .{review_dir});
    defer allocator.free(summary_path);
    const summary = try std.fmt.allocPrint(allocator, "---\ndate: {s}\nverdict: cancelled\n---\n\n# Review Summary #{s}\n\nCancelled without a verdict.\n", .{ &date.today(allocator, io), id_str });
    defer allocator.free(summary);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = summary_path, .data = summary });

    try Io.Dir.cwd().createDirPath(io, done_dir);
    try Io.Dir.rename(.cwd(), review_dir, .cwd(), done_path, io);
    try cli.print(io, "Cancelled review #{s}\n", .{id_str});
}

fn add(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 3) cli.fail(io, "usage: lh review add <id> <perspective> <finding>", .{});

    const perspective: []const u8 = args[1];
    const finding: []const u8 = args[2];
    if (!isSafeName(perspective)) {
        cli.fail(io, "perspective must use only letters, digits, - or _: {s}", .{perspective});
    }

    var id_buf: ids.Buf = undefined;
    const id_str = ids.normalize(&id_buf, args[0]) catch cli.fail(io, "invalid review id: {s}", .{args[0]});

    const lock_path = try std.fmt.allocPrint(allocator, "{s}/tmp/review-{s}.lock", .{ lh, id_str });
    defer allocator.free(lock_path);

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const review_dir = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ active_dir, id_str });
    defer allocator.free(review_dir);
    if (!files.exists(io, review_dir)) cli.fail(io, "active review #{s} not found", .{id_str});

    const file_path = try std.fmt.allocPrint(allocator, "{s}/{s}.md", .{ review_dir, perspective });
    defer allocator.free(file_path);

    if (!files.exists(io, file_path)) {
        const header = try std.fmt.allocPrint(allocator, "---\nperspective: {s}\ndate: {s}\n---\n\n# {s} Review\n\n## Findings\n\n", .{ perspective, &date.today(allocator, io), perspective });
        defer allocator.free(header);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = header, .flags = .{ .exclusive = true } });
    }

    const text = try std.fmt.allocPrint(allocator, "{s}\n\n", .{finding});
    defer allocator.free(text);
    try files.append(io, file_path, text);

    try cli.print(io, "Added finding to review #{s} ({s})\n", .{ id_str, perspective });
}

fn verdict(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 2) cli.fail(io, "usage: lh review verdict <id> <approve|request-changes>", .{});

    const verdict_str: []const u8 = args[1];
    for (verdicts) |v| {
        if (std.mem.eql(u8, v, verdict_str)) break;
    } else cli.fail(io, "verdict must be approve or request-changes: {s}", .{verdict_str});

    var id_buf: ids.Buf = undefined;
    const id_str = ids.normalize(&id_buf, args[0]) catch cli.fail(io, "invalid review id: {s}", .{args[0]});

    const review_dir = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ active_dir, id_str });
    defer allocator.free(review_dir);
    if (!files.exists(io, review_dir)) cli.fail(io, "active review #{s} not found", .{id_str});

    const summary_path = try std.fmt.allocPrint(allocator, "{s}/summary.md", .{review_dir});
    defer allocator.free(summary_path);

    const summary = try std.fmt.allocPrint(allocator, "---\ndate: {s}\nverdict: {s}\n---\n\n# Review Summary #{s}\n\nVerdict: **{s}**\n", .{ &date.today(allocator, io), verdict_str, id_str, verdict_str });
    defer allocator.free(summary);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = summary_path, .data = summary });

    if (std.mem.eql(u8, verdict_str, "approve")) {
        const done_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ done_dir, id_str });
        defer allocator.free(done_path);
        if (files.exists(io, done_path)) cli.fail(io, "{s} already exists", .{done_path});
        try Io.Dir.cwd().createDirPath(io, done_dir);
        try Io.Dir.rename(.cwd(), review_dir, .cwd(), done_path, io);
    }

    try cli.print(io, "Verdict: {s} for review #{s}\n", .{ verdict_str, id_str });
}

fn listReviews(allocator: std.mem.Allocator, io: Io) !void {
    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;

    const active = try listIds(allocator, io, active_dir);
    defer freeIds(allocator, active);
    const done = try listIds(allocator, io, done_dir);
    defer freeIds(allocator, done);

    if (active.len + done.len == 0) try w.writeAll("No reviews.\n");
    for (active) |id| try w.print("#{s}  active\n", .{id});
    for (done) |id| try w.print("#{s}  done\n", .{id});
    try w.flush();
}

fn showReview(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh review show <id>", .{});

    const review_dir = try findReviewDir(allocator, io, args[0]);
    defer allocator.free(review_dir);

    var dir = try Io.Dir.cwd().openDir(io, review_dir, .{ .iterate = true });
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    defer {
        for (names.items) |n| allocator.free(n);
        names.deinit(allocator);
    }
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
        try names.append(allocator, try allocator.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThanSummaryLast);

    if (names.items.len == 0) try cli.write(io, "No findings yet.\n");
    for (names.items) |name| {
        const content = try dir.readFileAlloc(io, name, allocator, .limited(16 << 20));
        defer allocator.free(content);
        try cli.write(io, content);
        try cli.write(io, "\n");
    }
}

fn showDiff(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh review diff <id>", .{});

    const review_dir = try findReviewDir(allocator, io, args[0]);
    defer allocator.free(review_dir);

    const diff_path = try std.fmt.allocPrint(allocator, "{s}/diff.patch", .{review_dir});
    defer allocator.free(diff_path);

    const content = try files.readOptional(io, allocator, diff_path, 64 << 20) orelse
        cli.fail(io, "{s} not found", .{diff_path});
    defer allocator.free(content);

    try cli.write(io, content);
}

// --- helpers ---

/// Active or done directory of a review. Caller owns the returned path.
fn findReviewDir(allocator: std.mem.Allocator, io: Io, id_text: []const u8) ![]u8 {
    var id_buf: ids.Buf = undefined;
    const id_str = ids.normalize(&id_buf, id_text) catch cli.fail(io, "invalid review id: {s}", .{id_text});
    for ([_][]const u8{ active_dir, done_dir }) |parent| {
        const path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ parent, id_str });
        if (files.exists(io, path)) return path;
        allocator.free(path);
    }
    cli.fail(io, "review #{s} not found", .{id_str});
}

fn listIds(allocator: std.mem.Allocator, io: Io, dir_path: []const u8) ![]const []const u8 {
    var result: std.ArrayList([]const u8) = .empty;
    errdefer freeIds(allocator, result.items);

    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return result.toOwnedSlice(allocator),
        else => return err,
    };
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        try result.append(allocator, try allocator.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, result.items, {}, lessThanNumeric);
    return result.toOwnedSlice(allocator);
}

fn freeIds(allocator: std.mem.Allocator, list: []const []const u8) void {
    for (list) |item| allocator.free(item);
    allocator.free(list);
}

fn lessThanNumeric(_: void, a: []const u8, b: []const u8) bool {
    const na = std.fmt.parseInt(u32, a, 10) catch 0;
    const nb = std.fmt.parseInt(u32, b, 10) catch 0;
    return na < nb;
}

fn lessThanSummaryLast(_: void, a: []const u8, b: []const u8) bool {
    const a_summary = std.mem.eql(u8, a, "summary.md");
    const b_summary = std.mem.eql(u8, b, "summary.md");
    if (a_summary != b_summary) return b_summary;
    return std.mem.lessThan(u8, a, b);
}

/// Letters, digits, '-' and '_' only, so the name is safe as a file name.
fn isSafeName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    }
    return !std.mem.eql(u8, name, "summary");
}

test isSafeName {
    try std.testing.expect(isSafeName("security"));
    try std.testing.expect(isSafeName("api-design_2"));
    try std.testing.expect(!isSafeName("../x"));
    try std.testing.expect(!isSafeName("a/b"));
    try std.testing.expect(!isSafeName(""));
    try std.testing.expect(!isSafeName("summary"));
}
