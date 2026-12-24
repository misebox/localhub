const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const branches = @import("../lib/branches.zig");
const cli = @import("../lib/cli.zig");
const creating = @import("../lib/creating.zig");
const db_mod = @import("../lib/db.zig");
const git = @import("../lib/git.zig");
const item_cmd = @import("item.zig");
const lists = @import("../api/lists.zig");
const merging = @import("../lib/merging.zig");
const paths = @import("../lib/paths.zig");
const print_json = @import("print_json.zig");
const publishing = @import("../lib/publishing.zig");
const show_mod = @import("show.zig");
const triggering = @import("../lib/triggering.zig");
const updating = @import("../lib/updating.zig");
const web = @import("../lib/web.zig");

const Args = args_mod.Args;
const Writer = std.Io.Writer;
const issues = db_mod.issues;
const items = db_mod.items;
const proposals = db_mod.proposals;
const triggers = db_mod.triggers;

pub const usage =
    \\Usage: lh pr <subcommand> [args]   (also: lh proposal)
    \\
    \\  create [--title <t>] [--body <text> | --file <path>]
    \\         [--issue <ids> | --no-issue] [--branch <name>] [--base <branch>]
    \\         [--draft]
    \\                       Propose to merge the current branch. Without --title:
    \\                       the issue's title, or the subject of the first commit.
    \\                       Without --issue: the issue of the branch
    \\  list [--state open|closed|all] [--json | --web]
    \\                       Open proposals, drafts included. --state: those in
    \\                       that state; merged ones are closed. --json: as
    \\                       JSON. --web: in the browser, while `lh serve` runs
    \\  ready <id>           Take the draft mark off an open proposal
    \\  draft <id>           Mark an open proposal as a draft
    \\  diff <id> [--from <commit>] [--to <commit>]
    \\                       The changes. --from: only those after a commit
    \\  approve <id>         Say that the newest commit can be merged
    \\  request-changes <id>
    \\                       Say that it needs changes first
    \\  withdraw <id>        Take back the verdict on the newest commit
    \\  update <id>          Merge the base branch into the branch. Conflicts are
    \\                       left in the files of its worktree for you to solve
    \\  merge <id> [--squash] [--keep-open] [--keep-branch | --delete-branch]
    \\                       Merge an approved proposal into its base branch and
    \\                       close its issues. --squash: one commit without the
    \\                       branch's history. --keep-open: leave the issues open
    \\  publish <id> [--base <branch>] [--draft]
    \\                       Make an approved proposal a pull request on GitHub with
    \\                       `gh pr create`, to merge it there. Push the branch
    \\                       first. --base: a branch of the remote to merge into,
    \\                       instead of the proposal's base. --draft: a draft pull
    \\                       request, also of a draft or an unapproved proposal
    \\  link <id> <issue>... Connect issues to the proposal
    \\  unlink <id> <issue>...
    \\  check <id>           Run the triggers on proposal that match it again, on the
    \\                       newest commit, in the background. They also run when a
    \\                       proposal is made, and on new commits while `lh serve`
    \\                       runs (`lh trigger`)
    \\
    \\Shared with issues (`lh pr <verb> --help` for each):
    \\  show <id> [--json | --web]
    \\                       The proposal with its comments, commits and events
    \\  edit <id> [--title <title>] [--body <text>] [--branch <name>] [--base <branch>]
    \\                       Change its title or text. --branch: give it a branch
    \\                       if it has none, or another, such as after a rename.
    \\                       --base: merge it into another branch; the verdicts
    \\                       before no longer count, and the triggers run again
    \\  close <id>, reopen <id>, delete <id>, history <id>
    \\
    \\Comments go with `lh comment`, such as
    \\lh comment add 13 "..." --at src/a.zig:12.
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
    withdraw,
    update,
    merge,
    publish,
    link,
    unlink,
    check,
};

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    if (item_cmd.sharedCommand(list_args[0])) |command| return item_cmd.runIn(app, command, .proposal, list_args[1..]);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown proposal subcommand: {s} (run `lh pr --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .create => "lh pr create [--title <t>] [--body <text> | --file <path>] [--issue <ids> | --no-issue] [--branch <name>] [--base <branch>] [--draft]",
        .list => "lh pr list [--state open|closed|all] [--json | --web]",
        .ready => "lh pr ready <id>",
        .draft => "lh pr draft <id>",
        .diff => "lh pr diff <id> [--from <commit>] [--to <commit>]",
        .approve => "lh pr approve <id>",
        .@"request-changes" => "lh pr request-changes <id>",
        .withdraw => "lh pr withdraw <id>",
        .update => "lh pr update <id>",
        .merge => "lh pr merge <id> [--squash] [--keep-open] [--keep-branch | --delete-branch]",
        .publish => "lh pr publish <id> [--base <branch>] [--draft]",
        .link => "lh pr link <id> <issue>...",
        .unlink => "lh pr unlink <id> <issue>...",
        .check => "lh pr check <id>",
    } };
    switch (sub) {
        .create => try create(app, &args),
        .list => try list(app, &args),
        .ready => try setDraft(app, onlyId(&args), false),
        .draft => try setDraft(app, onlyId(&args), true),
        .diff => try diff(app, &args),
        .approve => try judge(app, onlyId(&args), .approved),
        .@"request-changes" => try judge(app, onlyId(&args), .changes_requested),
        .withdraw => try withdraw(app, onlyId(&args)),
        .update => try update(app, onlyId(&args)),
        .merge => try merge(app, &args),
        .publish => try publish(app, &args),
        .link => try link(app, &args, true),
        .unlink => try link(app, &args, false),
        .check => try check(app, onlyId(&args)),
    }
}

fn check(app: *App, id: u32) !void {
    const names = try triggering.startOfProposal(app, id, .proposal, null, .forced);
    const commits = try app.commitsOf(id) orelse app.fail("#{d} has no branch", .{id});
    try app.print("Started {s} on #{d} at {s}; `lh pr show {d}` shows how they end\n", .{ try std.mem.join(app.arena, ", ", names), id, commits.head[0..10], id });
}

/// Starts the triggers on `event` that match a proposal. A failure only warns, as
/// the change they follow is done.
pub fn startTriggers(app: *App, id: u32, event: triggers.Event, commit: ?[]const u8) void {
    startWith(app, id, event, commit, .new);
}

/// Starts all the triggers on proposal that match, also those that ran on the
/// newest commit, such as after the base branch changed.
pub fn startAgain(app: *App, id: u32) void {
    startWith(app, id, .proposal, null, .again);
}

fn startWith(app: *App, id: u32, event: triggers.Event, commit: ?[]const u8, start: triggering.Start) void {
    const names = triggering.startOfProposal(app, id, event, commit, start) catch |err| {
        cli.warn(app.io, "the triggers on {t} did not start: {s}", .{ event, app.db.explain(err) orelse @errorName(err) });
        return;
    };
    if (names.len == 0) return;
    const joined = std.mem.join(app.arena, ", ", names) catch return;
    cli.print(app.io, "Started {s}; `lh pr show {d}` shows how they end\n", .{ joined, id }) catch {};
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
    const base = base_arg orelse try creating.baseOf(app, current);
    // A draft can be made before its branch: from the base branch or a detached HEAD.
    const branch: ?[]const u8 = if (current) |name| (if (std.mem.eql(u8, name, base)) null else name) else null;
    if (branch == null and !is_draft) app.fail("switch to the branch to merge, or pass --branch (a --draft needs none)", .{});

    const id = try creating.createProposal(app, .{
        .title = title,
        .body = if (file) |path| try readText(app, path) else body orelse "",
        .branch = branch,
        .base_branch = base,
        .issues = issue_ids,
        .is_draft = is_draft,
    });
    try app.commit();
    app.noteWork(&.{id});

    const item = try items.get(&app.db, app.arena, id);
    try app.print("Created {s}proposal #{d}: {s}\n", .{ if (is_draft) "draft " else "", id, item.title });
    if (branch) |name| {
        try app.print("{s} into {s}\n", .{ name, base });
        try app.warnUncommitted(name);
    }
    startTriggers(app, id, .proposal, null);
}

fn readText(app: *App, path: []const u8) ![]const u8 {
    const full = try paths.fromInvocation(app.arena, path);
    return std.Io.Dir.cwd().readFileAlloc(app.io, full, app.arena, .limited(1 << 20)) catch |err|
        app.fail("cannot read {s}: {t}", .{ path, err });
}

// ---- List ----

fn list(app: *App, args: *Args) !void {
    var shown: items.StateFilter = .open;
    var is_json = false;
    var page: web.Options = .{};
    while (args.next()) |arg| {
        if (args.enumOption(items.StateFilter, arg, "--state")) |value| {
            shown = value;
        } else if (args_mod.isFlag(arg, "--json")) {
            is_json = true;
        } else if (!page.take(arg)) args.unexpected(arg);
    }
    page.check(app.io);
    if (page.web) return web.open(app, try std.fmt.allocPrint(app.arena, "/proposals?state={t}", .{shown}), page);
    if (is_json) return print_json.all(app, lists.listProposals, .{ .state = shown });
    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    try writeList(app, &stdout.interface, shown);
    try stdout.interface.flush();
}

/// One "#13   open (draft)    Title  (approved, 2 unresolved, conflicts)" line per
/// proposal in `shown`; the notes of a published one start with its URL.
pub fn writeList(app: *App, w: *Writer, shown: items.StateFilter) !void {
    const all = try proposals.list(&app.db, app.arena);
    std.mem.reverse(proposals.Summary, all);
    for (all) |proposal| {
        if (!shown.matches(proposal.state)) continue;
        try w.print("#{d: <4} {s: <15} {s}", .{ proposal.id, items.describe(proposal.state, proposal.mark), proposal.title });
        var notes: std.ArrayList([]const u8) = .empty;
        if (proposal.published_url) |url| try notes.append(app.arena, url);
        if (proposal.state == .open) if (try app.commitsOf(proposal.id)) |commits| {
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

fn setDraft(app: *App, id: u32, is_draft: bool) !void {
    try app.begin();
    const item = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    if (item.state == .closed and item.mark != .merged) app.fail("#{d} is closed: use `lh pr reopen {d}`", .{ id, id });
    try proposals.setDraft(&app.db, app.arena, id, is_draft, app.by);
    try app.commit();
    try app.print("#{d} is {s}\n", .{ id, if (is_draft) "a draft" else "ready" });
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
    if (verdict == .approved) startTriggers(app, id, .approved, null);
}

fn withdraw(app: *App, id: u32) !void {
    try app.begin();
    _ = try items.getLiveOf(&app.db, app.arena, id, .proposal);
    const commits = try app.commitsOf(id) orelse app.fail("the branch of #{d} is gone", .{id});
    try proposals.withdrawVerdict(&app.db, app.arena, id, commits.head, app.by);
    try app.commit();
    try app.print("#{d} at {s}: verdict withdrawn\n", .{ id, commits.head[0..10] });
}

fn link(app: *App, args: *Args, is_linked: bool) !void {
    const id = nextId(args) orelse args.fail();
    var ids: std.ArrayList(u32) = .empty;
    while (nextId(args)) |issue| try ids.append(app.arena, issue);
    if (ids.items.len == 0) args.fail();
    const is_changed = try app.arena.alloc(bool, ids.items.len);
    @memset(is_changed, true);
    try app.begin();
    for (ids.items, is_changed) |issue, *changed| {
        if (is_linked) {
            try proposals.link(&app.db, app.arena, id, issue, app.by);
        } else changed.* = try proposals.unlink(&app.db, app.arena, id, issue, app.by);
    }
    try app.commit();
    for (ids.items, is_changed) |issue, changed| try item_cmd.printLink(app, is_linked, id, issue, changed);
}

// ---- Update and merge ----

fn update(app: *App, id: u32) !void {
    try app.begin();
    const result = try updating.update(app, id, null);
    try app.commit();
    const branch = result.branch;
    switch (result.outcome) {
        .up_to_date => try app.print("{s} has everything of {s}\n", .{ branch, result.base_branch }),
        .merged => |commit| {
            try app.print("Merged {s} into {s} ({s})\n", .{ result.base_branch, branch, commit[0..10] });
            startTriggers(app, id, .proposal, null);
        },
        .conflicts => |files| {
            // Solving them needs the files: the merge leaves conflict markers there.
            const worktree = try git.worktreeOf(app.arena, app.io, branch) orelse app.fail(
                "{s} conflicts with {s} in {s}: run `git switch {s}` and `lh pr update {d}` again, or resolve them on the Conflicts tab of `lh pr show {d} --web`",
                .{ branch, result.base_branch, try std.mem.join(app.arena, ", ", files), branch, id, id },
            );
            const merge_result = try git.runIn(app.arena, app.io, worktree, &.{ "merge", "--no-edit", result.base_branch });
            const unmerged = try git.runIn(app.arena, app.io, worktree, &.{ "diff", "--name-only", "--diff-filter=U" });
            if (merge_result.success() or unmerged.stdout.len == 0) app.fail("git merge failed: {s}", .{std.mem.trim(u8, merge_result.stderr, " \r\n")});
            try app.print("Conflicts in {s}. Edit these files, `git add` them and run `git commit`:\n{s}", .{ worktree, unmerged.stdout });
        },
    }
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
    const result = try merging.merge(app, id, .{
        .is_squash = is_squash,
        .keeps_issues = keeps_issues,
        .deletes_branch = deletes_branch,
    });
    try app.commit();

    try app.print("Merged #{d} into {s} ({s})\n", .{ id, result.base_branch, result.commit[0..10] });
    for (result.closed_issues) |issue| try app.print("Closed #{d}\n", .{issue});
    if (result.kept_branch_reason) |reason| {
        cli.warn(app.io, "kept {s}: {s}", .{ result.branch, reason });
    } else if (deletes_branch) try app.print("Deleted the branch {s}\n", .{result.branch});
    startTriggers(app, id, .merged, result.commit);
}

fn publish(app: *App, args: *Args) !void {
    const id = nextId(args) orelse args.fail();
    var options: publishing.Options = .{};
    while (args.next()) |arg| {
        if (args.option(arg, "--base")) |value| {
            options.base = value;
        } else if (args_mod.isFlag(arg, "--draft")) {
            options.is_draft = true;
        } else args.unexpected(arg);
    }
    const url = try publishing.publish(app, id, null, options);
    try app.print("Published #{d} as {s}{s}\n", .{ id, url, if (options.is_draft) " (draft)" else "" });
}
