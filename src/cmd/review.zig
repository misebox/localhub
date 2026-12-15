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
const issue_cmd = @import("issue.zig");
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
            \\  link <id> <issue>...          Make the review belong to these issues too
            \\  unlink <id> [<issue>...]      Make it no longer belong to them (default: to any)
            \\  merge <id> [--squash] [--keep-open] [--delete-branch]
            \\                                Merge the approved review's branch, as reviewed,
            \\                                into its base branch, and close its issues.
            \\                                --squash: one commit without the branch's history.
            \\                                --keep-open: leave the issues open.
            \\                                --delete-branch: then delete the branch (and its
            \\                                worktree under .lh-worktrees/)
            \\  resolve <id> <finding>... [--in <review>] [--note <text>]
            \\                                Mark findings of review <id>, such as security.2
            \\                                (as `show` names them), handled. --in: the review
            \\                                that checked it; --note: how, added as a reply
            \\  unresolve <id> <finding>...   Open them again
            \\  reply <id> <finding> <text>   Reply to a finding, for example why it stays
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
    } else if (std.mem.eql(u8, sub, "merge")) {
        try merge(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "resolve")) {
        try resolve(allocator, io, rest, true);
    } else if (std.mem.eql(u8, sub, "unresolve")) {
        try resolve(allocator, io, rest, false);
    } else if (std.mem.eql(u8, sub, "reply")) {
        try reply(allocator, io, rest);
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
    // `lh review merge` merges only this commit.
    const head_out = try git.runOrFail(allocator, io, &.{ "rev-parse", "HEAD" });
    defer allocator.free(head_out);
    const head = std.mem.trim(u8, head_out, " \r\n");
    const info = try std.fmt.allocPrint(allocator, "---\nissue: {s}\nbranch: {s}\nhead: {s}\nbase: {s}\ncreated: {s}\n---\n", .{ issue_norm orelse "", branch orelse "", head, base, &date.today(allocator, io) });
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
    if (issue_norm != null) {
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();
        const open = try openFindings(arena_state.allocator(), io, id_str);
        if (open.earlier.len > 0) {
            var buf: [4096]u8 = undefined;
            var fw = cli.stdoutWriter(io, &buf);
            try fw.interface.print("Unresolved findings of earlier reviews ({d}); check them in this one:\n", .{open.earlier.len});
            try view.writeOpenList(&fw.interface, open.earlier);
            try fw.interface.flush();
        }
    }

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

/// Put the verdict in the timelines of the review's issues.
fn recordVerdict(allocator: std.mem.Allocator, io: Io, review_dir: []const u8, id_str: []const u8, verdict_str: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const info = try readInfoAt(arena_state.allocator(), io, review_dir);
    const detail = try std.fmt.allocPrint(arena_state.allocator(), "{s} {s}", .{ id_str, verdict_str });
    for (info.issues) |issue| try history.record(allocator, io, issue, .review_verdict, detail);
}

fn readInfoAt(arena: std.mem.Allocator, io: Io, review_dir: []const u8) !view.Info {
    var dir = try Io.Dir.cwd().openDir(io, review_dir, .{});
    defer dir.close(io);
    return view.readInfo(arena, io, dir);
}

/// Replace the info file's field `name`, or write an info file with it:
/// reviews from before lh 0.2 have none.
fn setInfoField(allocator: std.mem.Allocator, io: Io, review_dir: []const u8, name: []const u8, value: []const u8) !void {
    const info_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ review_dir, view.info_file });
    defer allocator.free(info_path);
    const old_info = try files.readOptional(io, allocator, info_path, 1 << 16);
    defer if (old_info) |o| allocator.free(o);
    const updated = if (old_info) |o|
        try issues.putFrontmatterField(allocator, o, name, value) orelse
            cli.fail(io, "{s} has no frontmatter", .{info_path})
    else
        try std.fmt.allocPrint(allocator, "---\n{s}: {s}\n---\n", .{ name, value });
    defer allocator.free(updated);
    try files.writeAtomic(io, info_path, updated);
}

/// `lh review link <id> <issue>...` adds issues the review belongs to;
/// `lh review unlink <id> [<issue>...]` removes them, or all.
fn setIssue(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8, linking: bool) !void {
    if (linking and args.len < 2) cli.fail(io, "usage: lh review link <id> <issue>...", .{});
    if (!linking and args.len < 1) cli.fail(io, "usage: lh review unlink <id> [<issue>...]", .{});

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/review.lock");
    defer lk.release();

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const review_dir = try findReviewDir(arena, io, args[0]);
    const id_str = std.fs.path.basename(review_dir);
    const old = (try readInfoAt(arena, io, review_dir)).issues;

    // The issues named, normalized ("3" -> "003").
    const given = try arena.alloc([]const u8, args.len - 1);
    for (args[1..], given) |a, *g| {
        var buf: ids.Buf = undefined;
        g.* = try arena.dupe(u8, ids.normalize(&buf, a) catch cli.fail(io, "invalid issue id: {s}", .{a}));
        if (linking) {
            const path = try issues.find(arena, io, g.*) orelse cli.fail(io, "issue #{s} not found", .{a});
            _ = path;
        }
    }

    var kept: std.ArrayList([]const u8) = .empty;
    var changed: std.ArrayList([]const u8) = .empty;
    for (old) |o| {
        const named = for (given) |g| {
            if (std.mem.eql(u8, g, o)) break true;
        } else false;
        if (!linking and (given.len == 0 or named)) {
            try changed.append(arena, o);
        } else {
            try kept.append(arena, o);
        }
    }
    if (linking) {
        for (given) |g| {
            const present = for (kept.items) |k| {
                if (std.mem.eql(u8, k, g)) break true;
            } else false;
            if (present) continue;
            try kept.append(arena, g);
            try changed.append(arena, g);
        }
    }
    if (changed.items.len == 0) {
        if (linking) return cli.print(io, "Review #{s} already belongs to {s}\n", .{ id_str, try issueList(arena, given) });
        return cli.print(io, "Review #{s} does not belong to {s}\n", .{ id_str, if (given.len == 0) "any issue" else try issueList(arena, given) });
    }

    try setInfoField(allocator, io, review_dir, "issue", try std.mem.join(arena, " ", kept.items));
    for (changed.items) |c| try history.record(allocator, io, c, if (linking) .review_linked else .review_unlinked, id_str);
    try cli.print(io, "Review #{s} {s} {s}\n", .{ id_str, if (linking) "now belongs to" else "no longer belongs to", try issueList(arena, changed.items) });
}

/// "issue #001, #004".
fn issueList(arena: std.mem.Allocator, list: []const []const u8) ![]const u8 {
    var aw: Io.Writer.Allocating = .init(arena);
    try aw.writer.writeAll(if (list.len == 1) "issue " else "issues ");
    for (list, 0..) |i, n| try aw.writer.print("{s}#{s}", .{ if (n > 0) ", " else "", i });
    return aw.written();
}

// ── merge ──────────────────────────────────────────────────────────

/// `lh review merge <id> [--squash] [--keep-open] [--delete-branch]`: merge
/// the approved review's branch into its base, as the review saw it, and
/// close its issues.
fn merge(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const merge_usage = "usage: lh review merge <id> [--squash] [--keep-open] [--delete-branch]";
    var id_arg: ?[]const u8 = null;
    var squash = false;
    var keep_open = false;
    var delete_branch = false;
    for (args) |a| {
        if (std.mem.eql(u8, a, "--squash")) {
            squash = true;
        } else if (std.mem.eql(u8, a, "--keep-open")) {
            keep_open = true;
        } else if (std.mem.eql(u8, a, "--delete-branch")) {
            delete_branch = true;
        } else if (id_arg == null and !std.mem.startsWith(u8, a, "-")) {
            id_arg = a;
        } else {
            cli.fail(io, "unexpected argument: {s} ({s})", .{ a, merge_usage });
        }
    }
    const id_text = id_arg orelse cli.fail(io, "{s}", .{merge_usage});

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/review.lock");
    defer lk.release();

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var id_buf: ids.Buf = undefined;
    const id_str = ids.normalize(&id_buf, id_text) catch cli.fail(io, "invalid review id: {s}", .{id_text});
    const review_dir = try std.fmt.allocPrint(arena, "{s}/{s}", .{ done_dir, id_str });
    const summary = try files.readOptional(io, arena, try std.fmt.allocPrint(arena, "{s}/summary.md", .{review_dir}), 1 << 16);
    const verdict_str = if (summary) |s| issues.frontmatterField(s, "verdict") orelse "" else "";
    if (!std.mem.eql(u8, verdict_str, "approve")) {
        if (files.exists(io, try std.fmt.allocPrint(arena, "{s}/{s}", .{ active_dir, id_str })) or summary != null) {
            cli.fail(io, "review #{s} is not approved: only an approved review can be merged", .{id_str});
        }
        cli.fail(io, "review #{s} not found", .{id_str});
    }

    const info = try readInfoAt(arena, io, review_dir);
    if (info.merged) |m| cli.fail(io, "review #{s} is already merged ({s})", .{ id_str, m[0..@min(m.len, 10)] });
    const branch = info.branch orelse cli.fail(io, "review #{s} does not record its branch (it is older than lh 0.3)", .{id_str});
    const head = info.head orelse cli.fail(io, "review #{s} does not record its commit (it is older than lh 0.3)", .{id_str});
    const base = info.base orelse cli.fail(io, "review #{s} does not record its base branch", .{id_str});

    // Merge what was reviewed, nothing more.
    const tip = try revParse(arena, io, try std.fmt.allocPrint(arena, "refs/heads/{s}", .{branch})) orelse
        cli.fail(io, "branch {s} not found", .{branch});
    if (!std.mem.eql(u8, tip, head)) {
        cli.fail(io, "{s} has changed since review #{s} (it was {s}, it is {s}): start a new review", .{ branch, id_str, head[0..10], tip[0..10] });
    }
    if (try git.worktreeOf(arena, io, branch)) |wt| {
        if (try dirty(arena, io, wt)) cli.fail(io, "{s} has uncommitted changes in {s}; review #{s} saw them, but a merge takes only commits: commit them and start a new review", .{ branch, wt, id_str });
    }
    const base_wt = try git.worktreeOf(arena, io, base);
    if (base_wt) |wt| {
        if (try dirty(arena, io, wt)) cli.fail(io, "{s} has uncommitted changes in {s}: commit or stash them first", .{ base, wt });
    }
    const base_tip = try revParse(arena, io, try std.fmt.allocPrint(arena, "refs/heads/{s}", .{base})) orelse
        cli.fail(io, "base branch {s} not found", .{base});

    // Build the merge without touching any working tree; stop on conflicts.
    const mt = try git.run(arena, io, &.{ "merge-tree", "--write-tree", "--messages", base_tip, head });
    if (mt.exit_code == 1) {
        cli.fail(io, "{s} does not merge cleanly into {s}:\n{s}", .{ branch, base, std.mem.trim(u8, mt.stdout, "\n") });
    }
    if (!mt.success()) cli.fail(io, "git merge-tree failed: {s}", .{std.mem.trim(u8, mt.stderr, " \r\n")});
    const tree = std.mem.trim(u8, mt.stdout[0 .. std.mem.findScalar(u8, mt.stdout, '\n') orelse mt.stdout.len], " \r");

    var title_buf: std.ArrayList(u8) = .empty;
    try title_buf.print(arena, "Merge review#{d}: {s}", .{ std.fmt.parseInt(u32, id_str, 10) catch 0, branch });
    for (info.issues, 0..) |i, n| try title_buf.print(arena, "{s}issue#{d}", .{ if (n == 0) " (" else ", ", std.fmt.parseInt(u32, i, 10) catch 0 });
    if (info.issues.len > 0) try title_buf.append(arena, ')');
    const commit_args: []const []const u8 = if (squash)
        &.{ "commit-tree", tree, "-p", base_tip, "-m", title_buf.items }
    else
        &.{ "commit-tree", tree, "-p", base_tip, "-p", head, "-m", title_buf.items };
    const commit = std.mem.trim(u8, git.runOrFail(arena, io, commit_args) catch cli.fail(io, "git commit-tree failed", .{}), " \r\n");

    // Move the base branch; where it is checked out, its files move with it.
    if (base_wt) |wt| {
        const r = try git.run(arena, io, &.{ "-C", wt, "merge", "--ff-only", "--quiet", commit });
        if (!r.success()) cli.fail(io, "could not update {s} in {s}: {s}", .{ base, wt, std.mem.trim(u8, r.stderr, " \r\n") });
    } else {
        const ref = try std.fmt.allocPrint(arena, "refs/heads/{s}", .{base});
        const msg = try std.fmt.allocPrint(arena, "lh review merge {s}", .{id_str});
        _ = git.runOrFail(arena, io, &.{ "update-ref", "-m", msg, ref, commit, base_tip }) catch
            cli.fail(io, "could not update {s}", .{base});
    }

    try setInfoField(allocator, io, review_dir, "merged", commit);
    const detail = try std.fmt.allocPrint(arena, "{s} {s} {s} {s}", .{ id_str, commit, branch, base });
    for (info.issues) |i| try history.record(allocator, io, i, .merged, detail);
    try cli.print(io, "Merged review #{s}: {s} into {s} ({s})\n", .{ id_str, branch, base, commit[0..10] });

    if (!keep_open) {
        for (info.issues) |i| _ = try issue_cmd.close(allocator, io, i);
    }
    if (delete_branch) try deleteBranch(arena, io, branch, head);
}

/// Remove the merged branch, and the worktree under .lh-worktrees/ it is in.
/// Only while it is still at `head`, the commit merged: after --squash, git
/// does not see it as merged.
fn deleteBranch(arena: std.mem.Allocator, io: Io, branch: []const u8, head: []const u8) !void {
    if (try git.worktreeOf(arena, io, branch)) |wt| {
        const r = try git.run(arena, io, &.{ "worktree", "remove", wt });
        if (!r.success()) {
            cli.warn(io, "kept {s}: it is checked out in {s} ({s})", .{ branch, wt, std.mem.trim(u8, r.stderr, " \r\n") });
            return;
        }
        try cli.print(io, "Removed the worktree {s}\n", .{wt});
    }
    const ref = try std.fmt.allocPrint(arena, "refs/heads/{s}", .{branch});
    const r = try git.run(arena, io, &.{ "update-ref", "-d", ref, head });
    if (!r.success()) return cli.warn(io, "kept {s}: {s}", .{ branch, std.mem.trim(u8, r.stderr, " \r\n") });
    try cli.print(io, "Deleted the branch {s}\n", .{branch});
}

/// The commit `ref` names, or null.
fn revParse(arena: std.mem.Allocator, io: Io, ref: []const u8) !?[]const u8 {
    const out = git.runOrFail(arena, io, &.{ "rev-parse", "--verify", "--quiet", ref }) catch return null;
    return std.mem.trim(u8, out, " \r\n");
}

/// Whether the worktree at `path` has changes to tracked files.
fn dirty(arena: std.mem.Allocator, io: Io, path: []const u8) !bool {
    const out = try git.runOrFail(arena, io, &.{ "-C", path, "status", "--porcelain", "--untracked-files=no" });
    return out.len > 0;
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

    if (std.mem.eql(u8, verdict_str, "approve")) {
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();
        const open = try openFindings(arena_state.allocator(), io, id_str);
        const n = open.own + open.earlier.len;
        if (n > 0) cli.warn(io, "approving with {d} unresolved finding{s} (`lh review show {s}` lists them)", .{ n, if (n == 1) "" else "s", id_str });
    }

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
    const arena = arena_state.allocator();
    const review = try view.load(arena, io, review_dir, id, std.mem.startsWith(u8, review_dir, done_dir));
    const open = try openFindings(arena, io, id);
    var buf: [8192]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    try view.writeText(&fw.interface, review, open.earlier, try Io.File.stdout().isTty(io));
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

/// `lh review resolve` (`on`) and `unresolve`: rewrite the review's
/// `resolved` file, one line per resolved finding.
fn resolve(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8, on: bool) !void {
    const resolve_usage = if (on)
        "usage: lh review resolve <id> <finding>... [--in <review>] [--note <text>]"
    else
        "usage: lh review unresolve <id> <finding>...";
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var positional: std.ArrayList([]const u8) = .empty;
    var in: []const u8 = "";
    var note: []const u8 = "";
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a: []const u8 = args[i];
        const is_in = std.mem.eql(u8, a, "--in");
        if (on and (is_in or std.mem.eql(u8, a, "--note"))) {
            if (i + 1 >= args.len) cli.fail(io, "{s} needs a value ({s})", .{ a, resolve_usage });
            i += 1;
            if (is_in) {
                var buf: ids.Buf = undefined;
                in = try arena.dupe(u8, ids.normalize(&buf, args[i]) catch cli.fail(io, "invalid review id: {s}", .{args[i]}));
                _ = try findReviewDir(arena, io, in);
            } else {
                note = std.mem.trim(u8, args[i], " \t\r\n");
            }
        } else {
            try positional.append(arena, a);
        }
    }
    if (positional.items.len < 2) cli.fail(io, "{s}", .{resolve_usage});
    const targets = positional.items[1..];

    const review_dir = try findReviewDir(arena, io, positional.items[0]);
    const id = std.fs.path.basename(review_dir);
    const r = try view.load(arena, io, review_dir, id, std.mem.startsWith(u8, review_dir, done_dir));
    for (targets) |t| try requireFinding(arena, io, r, t);

    const lock_path = try std.fmt.allocPrint(arena, "{s}/tmp/review-{s}.lock", .{ lh, id });
    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    if (note.len > 0) {
        for (targets) |t| try appendReply(arena, io, review_dir, t, note);
    }

    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ review_dir, view.resolved_file });
    const old = try files.readOptional(io, arena, path, 1 << 20) orelse "";
    var out: Io.Writer.Allocating = .init(arena);
    var lines = std.mem.splitScalar(u8, old, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const fid = line[0 .. std.mem.findScalar(u8, line, '\t') orelse line.len];
        const replaced = for (targets) |t| {
            if (std.mem.eql(u8, t, fid)) break true;
        } else false;
        if (!replaced) try out.writer.print("{s}\n", .{line});
    }
    if (on) {
        for (targets) |t| try out.writer.print("{s}\t{s}\t{s}\n", .{ t, &date.today(allocator, io), in });
    }
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });

    for (targets) |t| try cli.print(io, "{s} {s} of review #{s}\n", .{ if (on) "Resolved" else "Reopened", t, id });
}

/// `lh review reply <id> <finding> <text>`.
fn reply(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len != 3) cli.fail(io, "usage: lh review reply <id> <finding> <text>", .{});
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const review_dir = try findReviewDir(arena, io, args[0]);
    const id = std.fs.path.basename(review_dir);
    const r = try view.load(arena, io, review_dir, id, std.mem.startsWith(u8, review_dir, done_dir));
    try requireFinding(arena, io, r, args[1]);
    const text = std.mem.trim(u8, args[2], " \t\r\n");
    if (text.len == 0) cli.fail(io, "the reply is empty", .{});

    const lock_path = try std.fmt.allocPrint(arena, "{s}/tmp/review-{s}.lock", .{ lh, id });
    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    try appendReply(arena, io, review_dir, args[1], text);
    try cli.print(io, "Replied to {s} of review #{s}\n", .{ args[1], id });
}

fn requireFinding(arena: std.mem.Allocator, io: Io, r: view.Review, fid: []const u8) !void {
    for (r.findings) |f| {
        if (std.mem.eql(u8, try f.id(arena), fid)) return;
    }
    cli.fail(io, "review #{s} has no finding {s} (`lh review show {s}` names them)", .{ r.id, fid, r.id });
}

/// Append a reply to the review's `replies` file; the caller holds its lock.
/// A text line that would start a new reply is indented by a space.
fn appendReply(arena: std.mem.Allocator, io: Io, review_dir: []const u8, fid: []const u8, text: []const u8) !void {
    const stamp = date.timestamp(arena, io);
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.print("### {s} {s} {s}\n\n", .{ fid, stamp[0..10], stamp[11..] });
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "### ")) try out.writer.writeByte(' ');
        try out.writer.print("{s}\n", .{line});
    }
    try out.writer.writeAll("\n");
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ review_dir, view.replies_file });
    try files.appendOrCreate(io, path, out.written());
}

/// Unresolved findings of review `id` (how many) and of the earlier reviews
/// of its issues.
fn openFindings(arena: std.mem.Allocator, io: Io, id: []const u8) !struct { own: usize, earlier: []const view.Finding } {
    const all = try view.loadAll(arena, io);
    for (all) |r| {
        if (std.mem.eql(u8, r.id, id)) return .{ .own = view.openCount(r), .earlier = try view.earlierOpen(arena, all, r) };
    }
    return .{ .own = 0, .earlier = &.{} };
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
