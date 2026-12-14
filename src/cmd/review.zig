const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const date = @import("../lib/date.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const history = @import("../lib/history.zig");
const ids = @import("../lib/ids.zig");
const issues = @import("../lib/issues.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");
const diff_mod = @import("../lib/diff.zig");
const view = @import("review_view.zig");
const web = @import("web.zig");

const lh = paths.localhub_dir;
const active_dir = lh ++ "/reviews/active";
const done_dir = lh ++ "/reviews/done";
const verdicts = [_][]const u8{ "approve", "request-changes" };

pub const usage =
    \\Usage: lh review <subcommand> [args]
            \\
            \\Subcommands:
            \\  start [--issue <id> | --no-issue] [--include-untracked]
            \\                                Start a new review: save the diff since the base
            \\                                branch. It belongs to issue <id>, or else to the
            \\                                current branch's issue; --no-issue: to none.
            \\                                --include-untracked adds new files that git does
            \\                                not track yet
            \\  add <id> <perspective> <msg> [--at <path>[:<line>]]
            \\                                Add a finding (perspective: letters, digits, - or _).
            \\                                --at: the file, and line in its new version, it is about
            \\  verdict <id> <approve|request-changes>  Set verdict; approve finishes the review
            \\  cancel <id>                   Finish an open review without a verdict
            \\  link <id> <issue>             Make the review belong to <issue>
            \\  unlink <id>                   Make it belong to no issue
            \\  list [--web]                  List reviews
            \\  show <id> [--web]             Findings next to the diff lines they are about
            \\                                (--web: the whole diff with them)
            \\  diff <id>                     Show saved diff (colored in a terminal)
            \\
            \\--web: open the page in the running `lh serve` (--no-open: print its URL).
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
    } else if (std.mem.eql(u8, sub, "link")) {
        try setIssue(allocator, io, rest, true);
    } else if (std.mem.eql(u8, sub, "unlink")) {
        try setIssue(allocator, io, rest, false);
    } else if (std.mem.eql(u8, sub, "list")) {
        const parsed = try web.takeOptions(allocator, io, rest);
        defer allocator.free(parsed.rest);
        if (parsed.rest.len > 0) cli.fail(io, "unexpected argument: {s} (usage: lh review list [--web])", .{parsed.rest[0]});
        if (parsed.options.web) return web.open(allocator, io, .reviews, parsed.options.no_open);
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
    var no_issue = false;
    var include_untracked = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--issue") and i + 1 < args.len) {
            issue_id = args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--no-issue")) {
            no_issue = true;
        } else if (std.mem.eql(u8, args[i], "--include-untracked")) {
            include_untracked = true;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }
    if (no_issue and issue_id != null) cli.fail(io, "--issue and --no-issue cannot be used together", .{});

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/review.lock");
    defer lk.release();
    // lh issue create and lh config set rewrite the same file.
    var config_lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer config_lk.release();

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    // The review belongs to the issue given, or else to the current branch's issue.
    const issue_path: ?[]u8 = if (issue_id) |iid|
        issues.find(allocator, io, iid) catch cli.fail(io, "invalid issue id: {s}", .{iid}) orelse
            cli.fail(io, "issue #{s} not found", .{iid})
    else if (no_issue)
        null
    else
        try issueOfCurrentBranch(allocator, io);
    defer if (issue_path) |p| allocator.free(p);
    var issue_buf: ids.Buf = undefined;
    const issue_norm: ?[]const u8 = if (issue_path) |p| blk: {
        const name = std.fs.path.basename(p);
        const n = name[0 .. std.mem.findScalar(u8, name, '-') orelse name.len];
        @memcpy(issue_buf[0..n.len], n);
        break :blk issue_buf[0..n.len];
    } else null;

    // The issue records the branch it started from; otherwise use the project's base branch.
    const issue_content: ?[]u8 = if (issue_path) |p| try Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(16 << 20)) else null;
    defer if (issue_content) |c| allocator.free(c);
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
    const info_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ review_dir, view.info_file });
    defer allocator.free(info_path);
    // The branch reviewed: file references in findings point into it.
    const branch = try git.currentBranch(allocator, io);
    defer if (branch) |b| allocator.free(b);
    const info = try std.fmt.allocPrint(allocator, "---\nissue: {s}\nbranch: {s}\nbase: {s}\ncreated: {s}\n---\n", .{ issue_norm orelse "", branch orelse "", base, &date.today(allocator, io) });
    defer allocator.free(info);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = info_path, .data = info });

    cfg.next_review_id = id + 1;
    try config_mod.write(io, config_path, cfg);
    if (issue_norm) |iid| try history.record(allocator, io, iid, .review_started, id_str);

    if (issue_norm) |iid| {
        try cli.print(io, "Started review #{s} for issue #{s}{s}\n", .{ id_str, iid, if (issue_id == null) " (the current branch's issue)" else "" });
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

/// Path of the current branch's issue, or null. Caller owns the result.
fn issueOfCurrentBranch(allocator: std.mem.Allocator, io: Io) !?[]u8 {
    const out = git.runOrFail(allocator, io, &.{ "branch", "--show-current" }) catch return null;
    defer allocator.free(out);
    const branch = std.mem.trim(u8, out, " \r\n");
    if (branch.len == 0) return null;
    return issues.findForBranch(allocator, io, branch);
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
    try recordVerdict(allocator, io, done_path, id_str, "cancelled");
    try cli.print(io, "Cancelled review #{s}\n", .{id_str});
}

/// Put the verdict in the timeline of the review's issue, if it has one.
fn recordVerdict(allocator: std.mem.Allocator, io: Io, review_dir: []const u8, id_str: []const u8, verdict_str: []const u8) !void {
    const issue = try issueOf(allocator, io, review_dir) orelse return;
    defer allocator.free(issue);
    const detail = try std.fmt.allocPrint(allocator, "{s} {s}", .{ id_str, verdict_str });
    defer allocator.free(detail);
    try history.record(allocator, io, issue, .review_verdict, detail);
}

/// The issue a review belongs to ("003"), or null. Caller owns the result.
fn issueOf(allocator: std.mem.Allocator, io: Io, review_dir: []const u8) !?[]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    var dir = try Io.Dir.cwd().openDir(io, review_dir, .{});
    defer dir.close(io);
    const info = try view.readInfo(arena_state.allocator(), io, dir);
    return if (info.issue) |i| try allocator.dupe(u8, i) else null;
}

/// `lh review link <id> <issue>` and `lh review unlink <id>`: set or clear
/// the issue a review belongs to.
fn setIssue(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8, linking: bool) !void {
    if (linking and args.len != 2) cli.fail(io, "usage: lh review link <id> <issue>", .{});
    if (!linking and args.len != 1) cli.fail(io, "usage: lh review unlink <id>", .{});

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/review.lock");
    defer lk.release();

    const review_dir = try findReviewDir(allocator, io, args[0]);
    defer allocator.free(review_dir);
    const id_str = std.fs.path.basename(review_dir);

    var issue_buf: ids.Buf = undefined;
    const new_issue: []const u8 = if (linking) blk: {
        const path = issues.find(allocator, io, args[1]) catch cli.fail(io, "invalid issue id: {s}", .{args[1]}) orelse
            cli.fail(io, "issue #{s} not found", .{args[1]});
        allocator.free(path);
        break :blk ids.normalize(&issue_buf, args[1]) catch unreachable; // find checked it
    } else "";

    const old_issue = try issueOf(allocator, io, review_dir);
    defer if (old_issue) |o| allocator.free(o);
    if (std.mem.eql(u8, old_issue orelse "", new_issue)) {
        if (linking) return cli.print(io, "Review #{s} already belongs to issue #{s}\n", .{ id_str, new_issue });
        return cli.print(io, "Review #{s} belongs to no issue\n", .{id_str});
    }

    const info_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ review_dir, view.info_file });
    defer allocator.free(info_path);
    const old_info = try files.readOptional(io, allocator, info_path, 1 << 16);
    defer if (old_info) |o| allocator.free(o);
    // Reviews from before lh 0.2 have no info file.
    const updated = if (old_info) |o|
        try issues.putFrontmatterField(allocator, o, "issue", new_issue) orelse
            cli.fail(io, "{s} has no frontmatter", .{info_path})
    else
        try std.fmt.allocPrint(allocator, "---\nissue: {s}\n---\n", .{new_issue});
    defer allocator.free(updated);
    try files.writeAtomic(io, info_path, updated);

    if (old_issue) |o| try history.record(allocator, io, o, .review_unlinked, id_str);
    if (linking) {
        try history.record(allocator, io, new_issue, .review_linked, id_str);
        try cli.print(io, "Review #{s} now belongs to issue #{s}\n", .{ id_str, new_issue });
    } else {
        try cli.print(io, "Review #{s} no longer belongs to issue #{s}\n", .{ id_str, old_issue orelse "" });
    }
}

fn add(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const add_usage = "usage: lh review add <id> <perspective> <finding> [--at <path>[:<line>]]";
    var positional: [3][]const u8 = undefined;
    var n_pos: usize = 0;
    var at: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--at")) {
            if (i + 1 >= args.len) cli.fail(io, "--at needs <path>[:<line>]", .{});
            i += 1;
            at = args[i];
        } else if (n_pos < positional.len) {
            positional[n_pos] = args[i];
            n_pos += 1;
        } else {
            cli.fail(io, "unexpected argument: {s} ({s})", .{ args[i], add_usage });
        }
    }
    if (n_pos < 3) cli.fail(io, "{s}", .{add_usage});

    const perspective: []const u8 = positional[1];
    const finding: []const u8 = std.mem.trim(u8, positional[2], " \t\r\n");
    if (!isSafeName(perspective)) {
        cli.fail(io, "perspective must use only letters, digits, - or _: {s}", .{perspective});
    }
    if (finding.len == 0) cli.fail(io, "the finding is empty", .{});
    const loc = if (at) |text| blk: {
        const l = view.parseLocation(std.mem.trim(u8, text, " ")) orelse
            cli.fail(io, "--at must be <path> or <path>:<line> (line from 1): {s}", .{text});
        break :blk .{ .path = try repoPath(allocator, io, l.path), .line = l.line };
    } else null;
    defer if (loc) |l| allocator.free(l.path);
    const heading = try view.findingHeading(allocator, if (loc) |l| l.path else null, if (loc) |l| l.line else 0);
    defer allocator.free(heading);

    var id_buf: ids.Buf = undefined;
    const id_str = ids.normalize(&id_buf, positional[0]) catch cli.fail(io, "invalid review id: {s}", .{positional[0]});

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

    const text = try std.fmt.allocPrint(allocator, "{s}\n\n{s}\n\n", .{ heading, finding });
    defer allocator.free(text);
    try files.append(io, file_path, text);

    try cli.print(io, "Added finding to review #{s} ({s})\n", .{ id_str, perspective });
    if (loc) |l| try warnIfNotInDiff(allocator, io, review_dir, l.path, l.line);
}

/// `path` relative to the top of the working tree, as the diff names files.
/// Accepts a path relative to where lh was started, or an absolute one.
/// Caller owns the result.
fn repoPath(allocator: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    const top_out = try git.runOrFail(allocator, io, &.{ "rev-parse", "--show-toplevel" });
    defer allocator.free(top_out);
    const top = std.mem.trim(u8, top_out, " \r\n");
    const full = try paths.fromInvocation(allocator, path);
    defer allocator.free(full);
    const rel = try std.fs.path.relativeAllocPosix(allocator, paths.invocation_dir, top, full);
    if (rel.len == 0 or std.mem.eql(u8, rel, "..") or std.mem.startsWith(u8, rel, "../")) {
        allocator.free(rel);
        cli.fail(io, "--at: {s} is outside the repository", .{path});
    }
    return rel;
}

fn warnIfNotInDiff(allocator: std.mem.Allocator, io: Io, review_dir: []const u8, path: []const u8, line: u32) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const diff_path = try std.fmt.allocPrint(arena, "{s}/diff.patch", .{review_dir});
    const patch = try files.readOptional(io, arena, diff_path, 64 << 20) orelse return;
    const parsed = try diff_mod.parse(arena, patch);
    const fi = view.fileIndex(parsed, path) orelse {
        cli.warn(io, "{s} is not in the diff; the finding is listed under \"Not in the diff\"", .{path});
        return;
    };
    if (line > 0 and parsed[fi].findNewLine(line) == null) {
        cli.warn(io, "line {d} of {s} is not in the diff; the finding is shown above the file's changes", .{ line, path });
    }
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
        try recordVerdict(allocator, io, done_path, id_str, verdict_str);
    } else {
        try recordVerdict(allocator, io, review_dir, id_str, verdict_str);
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
    const show_usage = "usage: lh review show <id> [--web [--no-open]]";
    const parsed = try web.takeOptions(allocator, io, args);
    defer allocator.free(parsed.rest);
    if (parsed.rest.len != 1 or parsed.rest[0].len == 0 or parsed.rest[0][0] == '-') cli.fail(io, "{s}", .{show_usage});

    const review_dir = try findReviewDir(allocator, io, parsed.rest[0]);
    defer allocator.free(review_dir);
    const id = std.fs.path.basename(review_dir);
    if (parsed.options.web) return web.open(allocator, io, .{ .review = id }, parsed.options.no_open);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const review = try view.load(arena_state.allocator(), io, review_dir, id, std.mem.startsWith(u8, review_dir, done_dir));
    var buf: [8192]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    try view.writeText(&fw.interface, review, try Io.File.stdout().isTty(io));
    try fw.interface.flush();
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

    // Piped output stays a plain patch, for `git apply` or a pager such as delta.
    if (!try Io.File.stdout().isTty(io)) return cli.write(io, content);
    var buf: [8192]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    try writeColoredDiff(&fw.interface, content);
    try fw.interface.flush();
}

/// The patch with git's colors: headers bold, hunks cyan, additions green,
/// deletions red.
fn writeColoredDiff(w: *Io.Writer, patch: []const u8) !void {
    var in_header = false;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, patch, "\n"), '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "diff --git ")) in_header = true;
        if (std.mem.startsWith(u8, line, "@@")) in_header = false;
        const color: []const u8 = if (in_header)
            "\x1b[1m"
        else if (std.mem.startsWith(u8, line, "@@"))
            "\x1b[36m"
        else if (std.mem.startsWith(u8, line, "+"))
            "\x1b[32m"
        else if (std.mem.startsWith(u8, line, "-"))
            "\x1b[31m"
        else
            "";
        if (color.len == 0) {
            try w.print("{s}\n", .{line});
        } else {
            try w.print("{s}{s}\x1b[0m\n", .{ color, line });
        }
    }
}

test writeColoredDiff {
    var buf: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try writeColoredDiff(&w, "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n c\n");
    try std.testing.expectEqualStrings("\x1b[1mdiff --git a/x b/x\x1b[0m\n\x1b[1m--- a/x\x1b[0m\n\x1b[1m+++ b/x\x1b[0m\n\x1b[36m@@ -1 +1 @@\x1b[0m\n\x1b[31m-a\x1b[0m\n\x1b[32m+b\x1b[0m\n c\n", w.buffered());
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
