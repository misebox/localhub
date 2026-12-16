const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const branches = @import("../lib/branches.zig");
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");
const show_mod = @import("show.zig");

const Args = args_mod.Args;
const Writer = std.Io.Writer;
const issues = db_mod.issues;
const items = db_mod.items;
const proposals = db_mod.proposals;

pub const usage =
    \\Usage: lh proposal <subcommand> [args]   (short: lh pr)
    \\
    \\  create [--title <t>] [--body <text> | --file <path>]
    \\         [--issue <ids> | --no-issue] [--branch <name>] [--base <branch>]
    \\         [--draft]
    \\                       Propose to merge the current branch. Without --title:
    \\                       the issue's title, or the subject of the first commit.
    \\                       Without --issue: the issue of the branch
    \\  list [--all]         Draft and open proposals; --all adds merged and closed
    \\  ready <id>           Open a draft
    \\  draft <id>           Make an open proposal a draft
    \\  diff <id> [--from <commit>] [--to <commit>]
    \\                       The changes. --from: only those after a commit
    \\  approve <id>         Say that the newest commit can be merged
    \\  request-changes <id>
    \\                       Say that it needs changes first
    \\  update <id>          Merge the base branch into the branch, in its worktree.
    \\                       Conflicts are left in the files for you to solve
    \\  merge <id> [--squash] [--keep-open] [--keep-branch | --delete-branch]
    \\                       Merge an approved proposal into its base branch and
    \\                       close its issues. --squash: one commit without the
    \\                       branch's history. --keep-open: leave the issues open
    \\  link <id> <issue>... Connect issues to the proposal
    \\  unlink <id> <issue>...
    \\
    \\show, edit, comment, resolve, close and delete work on issues and proposals
    \\alike: lh show 13, lh comment 13 "..." --at src/a.zig:12, ...
    \\
;

const Subcommand = enum {
    create,
    list,
    ready,
    draft,
    diff,
    approve,
    @"request-changes",
    update,
    merge,
    link,
    unlink,
};

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown proposal subcommand: {s} (run `lh pr --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .create => "lh pr create [--title <t>] [--body <text> | --file <path>] [--issue <ids> | --no-issue] [--branch <name>] [--base <branch>] [--draft]",
        .list => "lh pr list [--all]",
        .ready => "lh pr ready <id>",
        .draft => "lh pr draft <id>",
        .diff => "lh pr diff <id> [--from <commit>] [--to <commit>]",
        .approve => "lh pr approve <id>",
        .@"request-changes" => "lh pr request-changes <id>",
        .update => "lh pr update <id>",
        .merge => "lh pr merge <id> [--squash] [--keep-open] [--keep-branch | --delete-branch]",
        .link => "lh pr link <id> <issue>...",
        .unlink => "lh pr unlink <id> <issue>...",
    } };
    switch (sub) {
        .create => try create(app, &args),
        .list => try list(app, &args),
        .ready => try setState(app, onlyId(&args), .open),
        .draft => try setState(app, onlyId(&args), .draft),
        .diff => try diff(app, &args),
        .approve => try judge(app, onlyId(&args), .approved),
        .@"request-changes" => try judge(app, onlyId(&args), .changes_requested),
        .update => try update(app, onlyId(&args)),
        .merge => try merge(app, &args),
        .link => try link(app, &args, true),
        .unlink => try link(app, &args, false),
    }
}

fn nextId(args: *Args) ?u32 {
    const text = args.next() orelse return null;
    const target = args_mod.parseTarget(text) orelse args.unexpected(text);
    if (target.comment != null) args.unexpected(text);
    return target.item;
}

fn onlyId(args: *Args) u32 {
    const id = nextId(args) orelse args.fail();
    if (args.next()) |extra| args.unexpected(extra);
    return id;
}

// ---- Create ----

fn create(app: *App, args: *Args) !void {
    var title: ?[]const u8 = null;
    var body: ?[]const u8 = null;
    var file: ?[]const u8 = null;
    var issue_ids: ?[]const u32 = null;
    var branch_arg: ?[]const u8 = null;
    var base_arg: ?[]const u8 = null;
    var is_draft = false;
    while (args.next()) |arg| {
        if (args.option(arg, "--title")) |value| {
            title = value;
        } else if (args.option(arg, "--body")) |value| {
            body = value;
        } else if (args.option(arg, "--file")) |value| {
            file = value;
        } else if (args.option(arg, "--issue")) |value| {
            issue_ids = try args_mod.parseIds(app.arena, value) orelse args.unexpected(value);
        } else if (args_mod.isFlag(arg, "--no-issue")) {
            issue_ids = &.{};
        } else if (args.option(arg, "--branch")) |value| {
            branch_arg = value;
        } else if (args.option(arg, "--base")) |value| {
            base_arg = value;
        } else if (args_mod.isFlag(arg, "--draft")) {
            is_draft = true;
        } else args.unexpected(arg);
    }
    if (body != null and file != null) app.fail("pass --body or --file, not both", .{});

    try app.begin();
    const current = branch_arg orelse try git.currentBranch(app.arena, app.io);
    const owner: ?u32 = if (current) |name| try issues.findByBranch(&app.db, app.arena, name) else null;
    const base = base_arg orelse try baseOf(app, owner, current);
    // A draft can be made before its branch: from the base branch or a detached HEAD.
    const branch: ?[]const u8 = if (current) |name| (if (std.mem.eql(u8, name, base)) null else name) else null;
    if (branch == null and !is_draft) app.fail("switch to the branch to merge, or pass --branch (a --draft needs none)", .{});

    const linked = issue_ids orelse if (owner) |id| try app.arena.dupe(u32, &.{id}) else &.{};
    const first_subject = if (branch) |name| try firstSubject(app, name, base, is_draft) else null;
    const id = try proposals.create(&app.db, app.arena, .{
        .title = title orelse try defaultTitle(app, linked) orelse first_subject orelse app.fail("pass --title", .{}),
        .body = if (file) |path| try readText(app, path) else body orelse "",
        .branch = branch,
        .base_branch = base,
        .is_draft = is_draft,
        .issues = linked,
    }, app.by);
    _ = try app.commitsOf(id);
    try app.commit();

    const item = try items.get(&app.db, app.arena, id);
    try app.print("Created {s}proposal #{d}: {s}\n", .{ if (is_draft) "draft " else "", id, item.title });
    if (branch) |name| {
        try app.print("{s} into {s}\n", .{ name, base });
        try app.warnUncommitted(name);
    }
}

fn baseOf(app: *App, issue: ?u32, branch: ?[]const u8) ![]const u8 {
    if (issue) |id| for (try issues.listBranches(&app.db, app.arena, id)) |recorded| {
        if (std.mem.eql(u8, recorded.name, branch orelse "")) return recorded.base;
    };
    return app.baseBranch();
}

/// Subject of the oldest commit that only the branch has.
fn firstSubject(app: *App, branch: []const u8, base: []const u8, is_draft: bool) !?[]const u8 {
    const head = try branches.tip(app.arena, app.io, branch) orelse app.fail("branch {s} does not exist", .{branch});
    const base_tip = try branches.tip(app.arena, app.io, base) orelse app.fail("base branch {s} does not exist", .{base});
    const commits = try branches.listCommits(app.arena, app.io, 0, base_tip, head);
    if (commits.len > 0) return commits[0].info.subject;
    if (!is_draft) app.fail("{s} has no commits that {s} does not have", .{ branch, base });
    return null;
}

fn defaultTitle(app: *App, linked: []const u32) !?[]const u8 {
    if (linked.len == 0) return null;
    return (try items.get(&app.db, app.arena, linked[0])).title;
}

fn readText(app: *App, path: []const u8) ![]const u8 {
    const full = try paths.fromInvocation(app.arena, path);
    return std.Io.Dir.cwd().readFileAlloc(app.io, full, app.arena, .limited(1 << 20)) catch |err|
        app.fail("cannot read {s}: {t}", .{ path, err });
}

// ---- List ----

fn list(app: *App, args: *Args) !void {
    var shows_all = false;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--all")) shows_all = true else args.unexpected(arg);
    }
    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    try writeList(app, &stdout.interface, shows_all);
    try stdout.interface.flush();
}

/// One "#13  open    Title  (approved, 2 unresolved, conflicts)" line per proposal.
pub fn writeList(app: *App, w: *Writer, shows_finished: bool) !void {
    const all = try proposals.list(&app.db, app.arena);
    std.mem.reverse(proposals.Summary, all);
    for (all) |proposal| {
        if (proposal.state.isFinished() and !shows_finished) continue;
        try w.print("#{d: <4} {t: <8} {s}", .{ proposal.id, proposal.state, proposal.title });
        var notes: std.ArrayList([]const u8) = .empty;
        if (!proposal.state.isFinished()) if (try app.commitsOf(proposal.id)) |commits| {
            if (try proposals.verdictAt(&app.db, app.arena, proposal.id, commits.head)) |verdict| {
                try notes.append(app.arena, show_mod.verdictText(verdict));
            }
            if (try hasConflicts(app, proposal.base_branch, commits.head)) try notes.append(app.arena, "conflicts");
        };
        if (proposal.unresolved_count > 0) {
            try notes.append(app.arena, try std.fmt.allocPrint(app.arena, "{d} unresolved", .{proposal.unresolved_count}));
        }
        if (notes.items.len > 0) try w.print("  ({s})", .{try std.mem.join(app.arena, ", ", notes.items)});
        try w.writeAll("\n");
    }
}

fn hasConflicts(app: *App, base_branch: []const u8, head: []const u8) !bool {
    const base = try branches.tip(app.arena, app.io, base_branch) orelse return false;
    return try branches.tryMerge(app.arena, app.io, base, head) == .conflicts;
}

// ---- Review ----

fn setState(app: *App, id: u32, state: proposals.ActiveState) !void {
    try app.begin();
    const item = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    if (item.state == .closed) app.fail("#{d} is closed: use `lh reopen {d}`", .{ id, id });
    try proposals.setState(&app.db, app.arena, id, state, app.by);
    try app.commit();
    try app.print("#{d} is {s}\n", .{ id, if (state == .draft) "a draft" else "open" });
}

fn diff(app: *App, args: *Args) !void {
    const id = nextId(args) orelse args.fail();
    var from: ?[]const u8 = null;
    var to: ?[]const u8 = null;
    while (args.next()) |arg| {
        if (args.option(arg, "--from")) |value| {
            from = value;
        } else if (args.option(arg, "--to")) |value| {
            to = value;
        } else args.unexpected(arg);
    }
    _ = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const commits = try app.commitsOf(id) orelse app.fail("#{d} has no branch", .{id});
    const is_terminal = try std.Io.File.stdout().isTty(app.io);
    const result = try git.run(app.arena, app.io, &.{
        "diff",                   "--no-ext-diff",        if (is_terminal) "--color=always" else "--no-color", "--end-of-options",
        from orelse commits.base, to orelse commits.head, "--",
    });
    if (!result.success()) app.fail("{s}", .{std.mem.trim(u8, result.stderr, " \r\n")});
    try cli.write(app.io, result.stdout);
}

fn judge(app: *App, id: u32, verdict: proposals.Verdict) !void {
    try app.begin();
    _ = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const commits = try app.commitsOf(id) orelse app.fail("the branch of #{d} is gone", .{id});
    try proposals.judge(&app.db, app.arena, id, .{
        .verdict = verdict,
        .head = commits.head,
        .requires_resolved = app.config.require_resolved,
    }, app.by);
    const unresolved = try proposals.listUnresolved(&app.db, app.arena, id);
    try app.commit();
    try app.print("#{d} at {s}: {s}\n", .{ id, commits.head[0..10], show_mod.verdictText(verdict) });
    if (verdict == .approved and unresolved.len > 0) cli.warn(app.io, "{d} comments are unresolved", .{unresolved.len});
    const proposal = try proposals.get(&app.db, app.arena, id);
    if (proposal.branch) |branch| try app.warnUncommitted(branch);
}

fn link(app: *App, args: *Args, is_linked: bool) !void {
    const id = nextId(args) orelse args.fail();
    var ids: std.ArrayList(u32) = .empty;
    while (nextId(args)) |issue| try ids.append(app.arena, issue);
    if (ids.items.len == 0) args.fail();
    try app.begin();
    const change = if (is_linked) &proposals.link else &proposals.unlink;
    for (ids.items) |issue| try change(&app.db, app.arena, id, issue, app.by);
    try app.commit();
    const word = if (is_linked) "Linked" else "Unlinked";
    for (ids.items) |issue| try app.print("{s} #{d} and #{d}\n", .{ word, id, issue });
}

// ---- Update and merge ----

fn update(app: *App, id: u32) !void {
    _ = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const proposal = try proposals.get(&app.db, app.arena, id);
    const branch = proposal.branch orelse app.fail("#{d} has no branch", .{id});
    const worktree = try git.worktreeOf(app.arena, app.io, branch) orelse
        app.fail("run `git switch {s}` first: the merge needs its files", .{branch});
    if (try branches.dirtyWorktree(app.arena, app.io, branch) != null) app.fail("commit or stash the changes in {s} first", .{worktree});
    const result = try git.runIn(app.arena, app.io, worktree, &.{ "merge", "--no-edit", proposal.base_branch });
    if (result.success()) return app.print("{s} has everything of {s}\n", .{ branch, proposal.base_branch });

    const unmerged = try git.runIn(app.arena, app.io, worktree, &.{ "diff", "--name-only", "--diff-filter=U" });
    if (unmerged.stdout.len == 0) app.fail("git merge failed: {s}", .{std.mem.trim(u8, result.stderr, " \r\n")});
    try app.print("Conflicts in {s}. Edit these files, `git add` them and run `git commit`:\n{s}", .{ worktree, unmerged.stdout });
}

fn merge(app: *App, args: *Args) !void {
    const id = nextId(args) orelse args.fail();
    var is_squash = false;
    var keeps_issues = false;
    var deletes_branch = app.config.delete_branch_on_merge;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--squash")) {
            is_squash = true;
        } else if (args_mod.isFlag(arg, "--keep-open")) {
            keeps_issues = true;
        } else if (args_mod.isFlag(arg, "--keep-branch")) {
            deletes_branch = false;
        } else if (args_mod.isFlag(arg, "--delete-branch")) {
            deletes_branch = true;
        } else args.unexpected(arg);
    }

    try app.begin();
    const item = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const proposal = try proposals.get(&app.db, app.arena, id);
    if (item.state != .open) app.fail("#{d} is {t}; only an open proposal can be merged", .{ id, item.state });
    const branch = proposal.branch orelse app.fail("#{d} has no branch", .{id});
    const commits = try app.commitsOf(id) orelse app.fail("the branch {s} is gone", .{branch});
    try proposals.checkMergeable(&app.db, app.arena, id, .{ .head = commits.head, .requires_resolved = app.config.require_resolved });
    for ([_][]const u8{ branch, proposal.base_branch }) |name| {
        if (try branches.dirtyWorktree(app.arena, app.io, name)) |worktree| {
            app.fail("{s} has uncommitted changes in {s}: commit or stash them first", .{ name, worktree });
        }
    }
    const base = try branches.tip(app.arena, app.io, proposal.base_branch) orelse
        app.fail("base branch {s} does not exist", .{proposal.base_branch});
    const tree = switch (try branches.tryMerge(app.arena, app.io, base, commits.head)) {
        .clean => |tree| tree,
        .conflicts => |conflicts| app.fail("{s} conflicts with {s} in {s}: run `lh pr update {d}`", .{
            branch, proposal.base_branch, try std.mem.join(app.arena, ", ", conflicts), id,
        }),
    };
    const merge_commit = try branches.merge(app.arena, app.io, .{
        .base_branch = proposal.base_branch,
        .base = base,
        .head = commits.head,
        .tree = tree,
        .message = try std.fmt.allocPrint(app.arena, "Merge proposal#{d}: {s}", .{ id, item.title }),
        .is_squash = is_squash,
    });
    try proposals.recordMerge(&app.db, id, commits, merge_commit, app.by);
    const closed: []const u32 = if (keeps_issues) &.{} else try proposals.closeFinishedIssues(&app.db, app.arena, id, app.by);
    const kept_reason = if (deletes_branch) try deleteBranch(app, id, branch, proposal.base_branch, commits.head) else null;
    try app.commit();

    try app.print("Merged #{d} into {s} ({s})\n", .{ id, proposal.base_branch, merge_commit[0..10] });
    for (closed) |issue| try app.print("Closed #{d}\n", .{issue});
    if (kept_reason) |reason| {
        cli.warn(app.io, "kept {s}: {s}", .{ branch, reason });
    } else if (deletes_branch) try app.print("Deleted the branch {s}\n", .{branch});
}

/// Returns why the branch was kept, or null.
fn deleteBranch(app: *App, id: u32, branch: []const u8, base_branch: []const u8, head: []const u8) !?[]const u8 {
    for (try proposals.listInto(&app.db, app.arena, branch)) |other| {
        return try std.fmt.allocPrint(app.arena, "#{d} merges into it", .{other.id});
    }
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    const kept_reason = try branches.deleteMerged(app.arena, app.io, root, branch, base_branch, head);
    if (kept_reason == null) try items.addEvent(&app.db, id, .{ .kind = .branch_deleted, .detail = branch }, app.by);
    return kept_reason;
}
