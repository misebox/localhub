//! The commands that take a number and work on issues and proposals alike:
//! those that `lh issue` and `lh pr` share, `lh comment`, `lh agent ask`, and
//! the older short forms such as `lh show`.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const creating = @import("../lib/creating.zig");
const db_mod = @import("../lib/db.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const issue_cmd = @import("issue.zig");
const items_view = @import("../api/items.zig");
const paths = @import("../lib/paths.zig");
const print_json = @import("print_json.zig");
const proposal_mod = @import("proposal.zig");
const show_mod = @import("show.zig");
const visit_mod = @import("../lib/visit.zig");
const web = @import("../lib/web.zig");

const Args = args_mod.Args;
const Target = args_mod.Target;
const comments = db_mod.comments;
const issues = db_mod.issues;
const items = db_mod.items;

pub const Command = enum { show, edit, comment, reply, delete, history, resolve, unresolve, react, ask, close, reopen };

/// The command a command is run under, which decides its name and what it takes.
pub const Group = enum {
    /// The older short forms, such as `lh show 3`: an item of either kind, or a comment.
    none,
    issue,
    proposal,
    comment,
    agent,

    fn prefix(group: Group) []const u8 {
        return switch (group) {
            .none => "lh",
            .issue => "lh issue",
            .proposal => "lh pr",
            .comment => "lh comment",
            .agent => "lh agent",
        };
    }
};

/// The commands that `lh issue` and `lh pr` share.
const shared = [_]Command{ .show, .edit, .close, .reopen, .delete, .history };

/// The verbs of `lh comment`.
const comment_verbs = [_]struct { []const u8, Command }{
    .{ "add", .comment },     .{ "reply", .reply },         .{ "edit", .edit },   .{ "delete", .delete },
    .{ "resolve", .resolve }, .{ "unresolve", .unresolve }, .{ "react", .react },
};

/// The command of `lh issue <verb>` and `lh pr <verb>` that works on both kinds.
pub fn sharedCommand(verb: []const u8) ?Command {
    const command = std.meta.stringToEnum(Command, verb) orelse return null;
    return if (std.mem.findScalar(Command, &shared, command) != null) command else null;
}

/// The command of `lh comment <verb>`.
pub fn commentCommand(verb: []const u8) ?Command {
    for (comment_verbs) |entry| {
        if (std.mem.eql(u8, entry[0], verb)) return entry[1];
    }
    return null;
}

pub const comment_usage = blk: {
    var text: []const u8 = "Usage: lh comment <verb> [args]\n\n";
    for (comment_verbs) |entry| text = text ++ "  " ++ entry[0] ++ " " ++ syntax(entry[1], .comment) ++ "\n";
    break :blk text ++
        \\
        \\`lh comment <id> <text>` is short for `lh comment add`. Each verb:
        \\lh comment <verb> --help
        \\
    ;
};

fn verbOf(command: Command) []const u8 {
    return if (command == .comment) "add" else @tagName(command);
}

const link_options = "[--add-depends <ids>] [--remove-depends <ids>] [--add-related <ids>] [--remove-related <ids>] " ++
    "[--add-label <name>]... [--remove-label <name>]... [--parent <id>] [--add-sub-issue <ids>] [--remove-sub-issue <ids>]";

/// What a command takes, after its name.
fn syntax(command: Command, group: Group) []const u8 {
    return switch (command) {
        .show => "<id> [--json | --web [--no-open]]",
        .edit => switch (group) {
            .comment => "<id>.<n> --body <text>",
            .issue => "<id> [--title <title>] [--body <text>] [--type <type>] " ++ link_options,
            .proposal => "<id> [--title <title>] [--body <text>] [--branch <name>] [--base <branch>]",
            .none, .agent => "<id> [--title <title>] [--body <text>] [--type <type>] " ++ link_options ++ " [--branch <name>] [--base <branch>]",
        },
        .comment => "<id> <text> [--at <path>[:<line>]] [--category <name>]",
        .reply => "<id>.<n> <text>",
        .delete => if (group == .comment) "<id>.<n>" else "<id>",
        .history => "<id>[.<n>] [--json]",
        .resolve => "<id>.<n>... [--note <text>]",
        .unresolve => "<id>.<n>...",
        .react => "<id>[.<n>] ok|not-sure|explain|what|done [--remove]",
        .ask => "<id> [<note>] | <id> --cancel",
        .close => "<id>",
        .reopen => "<id>",
    };
}

fn about(command: Command) []const u8 {
    return switch (command) {
        .show =>
        \\Show an issue or a proposal with its comments, commits and events.
        \\--json: as JSON. --web: open its page of the running `lh serve`.
        \\--no-open: print the URL only.
        \\An agent first gets the waiting request of `lh ask`, which counts as seen
        \\after that, and what others changed since it last looked.
        ,
        .edit =>
        \\Change a title or a text you wrote. A human may also change what an agent
        \\wrote. The text before is kept in the history, with who changed it.
        \\--type: the type of an issue ("" for none; `lh issue --help` lists them).
        \\--add-depends 3,5: the issue waits for #3 and #5.
        \\--add-related 3,5: link related issues; neither waits for the other.
        \\--add-label <name>: label the issue; a new name makes a label. Repeat it
        \\for more.
        \\--parent 3: put the issue under #3 ("" for none).
        \\--add-sub-issue 6,7: put #6 and #7 under the issue, from under another
        \\parent too.
        \\--remove-depends, --remove-related, --remove-sub-issue, --remove-label:
        \\take them off.
        \\--branch: the branch of an open proposal, for a draft made without one or
        \\after a rename.
        \\--base: the branch an open proposal merges into. The verdicts before no
        \\longer count, and the triggers on proposal run again.
        \\Anyone may change the type, the links, the labels, the branch and the base.
        ,
        .comment =>
        \\Add a comment. --at: the line of the proposal's newest commit it is about.
        \\--category: the kind of finding, such as security, performance or style.
        ,
        .reply => "Reply to a comment.",
        .delete =>
        \\Delete an issue, a proposal or a comment you wrote. Its text stays in the
        \\history, its number is not used again, and git branches are kept.
        ,
        .history =>
        \\Show the texts before each edit and before the deletion.
        \\--json: as GET /api/issues/<id>/revisions or
        \\/api/proposals/<id>/revisions of `lh serve` answers.
        ,
        .resolve => "Mark comments as handled. --note: how, added as a reply.",
        .unresolve => "Open resolved comments again.",
        .react =>
        \\Answer with a reaction instead of words. A new one replaces your last one.
        \\  ok        Sounds good
        \\  not-sure  I cannot decide yet
        \\  explain   Please explain
        \\  what      This surprises me
        \\  done      I did it, please check
        ,
        .ask =>
        \\Ask an agent to look at an issue or a proposal, with a note if you like.
        \\The request waits until an agent shows it with `lh issue show <id>` or
        \\`lh pr show <id>`.
        \\--cancel: take back the waiting request.
        ,
        .close => "Close an issue, or a proposal without merging it.",
        .reopen => "Open a closed issue or proposal again.",
    };
}

pub fn writeUsage(io: std.Io, command: Command, group: Group) !void {
    try cli.print(io, "Usage: {s} {s} {s}\n\n{s}\n", .{ group.prefix(), verbOf(command), syntax(command, group), about(command) });
}

pub fn runFor(comptime command: Command, comptime group: Group) *const fn (*App, []const [:0]const u8) anyerror!void {
    return struct {
        fn run(app: *App, list: []const [:0]const u8) anyerror!void {
            return runIn(app, command, group, list);
        }
    }.run;
}

/// `lh comment <verb> ...`, and `lh comment <id> <text>` for `lh comment add`.
pub fn runComment(app: *App, list: []const [:0]const u8) anyerror!void {
    if (list.len == 0) return cli.write(app.io, comment_usage);
    if (commentCommand(list[0])) |command| return runIn(app, command, .comment, list[1..]);
    if (args_mod.parseTarget(list[0]) != null) return runIn(app, .comment, .comment, list);
    app.fail("unknown comment verb: {s} (run `lh comment --help`)", .{list[0]});
}

pub fn runIn(app: *App, command: Command, group: Group, list: []const [:0]const u8) !void {
    const usage = try std.fmt.allocPrint(app.arena, "{s} {s} {s}", .{ group.prefix(), verbOf(command), syntax(command, group) });
    var args: Args = .{ .io = app.io, .list = list, .usage = usage };
    try checkGroup(app, &args, command, group);
    return switch (command) {
        .show => show(app, &args),
        .edit => edit(app, &args),
        .comment => comment(app, &args),
        .reply => reply(app, &args),
        .delete => delete(app, &args),
        .history => showHistory(app, &args),
        .resolve => resolve(app, &args, true),
        .unresolve => resolve(app, &args, false),
        .react => react(app, &args),
        .ask => ask(app, &args),
        .close => close(app, try onlyItem(&args)),
        .reopen => reopen(app, try onlyItem(&args)),
    };
}

/// Refuses an item of the other kind under `lh issue` and `lh pr`, and an item
/// that is not a comment for `lh comment edit` and `lh comment delete`.
fn checkGroup(app: *App, args: *const Args, command: Command, group: Group) !void {
    if (args.list.len == 0) return;
    const target = args_mod.parseTarget(args.list[0]) orelse return;
    const kind: items.Kind = switch (group) {
        .issue => .issue,
        .proposal => .proposal,
        .comment => {
            if ((command == .edit or command == .delete) and target.comment == null) args.unexpected(args.list[0]);
            return;
        },
        .none, .agent => return,
    };
    const item = try items.get(&app.db, app.arena, target.item);
    if (item.kind == kind) return;
    const other = if (item.kind == .issue) "an issue" else "a proposal";
    app.fail("#{d} is {s}: use `lh {s} {s} {d}`", .{ target.item, other, item.kind.command(), @tagName(command), target.item });
}

fn nextTarget(args: *Args) Target {
    const text = args.next() orelse args.fail();
    return args_mod.parseTarget(text) orelse args.unexpected(text);
}

fn show(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    if (target.comment != null) args.fail();
    var is_json = false;
    var page: web.Options = .{};
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--json")) is_json = true else if (!page.take(arg)) args.unexpected(arg);
    }
    page.check(app.io);
    if (page.web) {
        const item = try items.get(&app.db, app.arena, target.item);
        return web.open(app, try std.fmt.allocPrint(app.arena, "/{t}s/{d}", .{ item.kind, item.id }), page);
    }
    const visit = try visit_mod.start(app, target.item);
    return if (is_json) print_json.item(app, target.item, visit) else show_mod.show(app, target.item, visit);
}

fn ask(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    if (target.comment != null) args.fail();
    const note = args.next() orelse "";
    if (args.next()) |extra| args.unexpected(extra);
    const is_cancelled = args_mod.isFlag(note, "--cancel");
    if (!is_cancelled and args_mod.isOption(note)) args.unexpected(note);

    try app.begin();
    if (is_cancelled) {
        try items.cancelAsk(&app.db, app.arena, target.item, app.by);
    } else {
        try items.ask(&app.db, app.arena, target.item, note, app.by);
    }
    const request = try items.findRequest(&app.db, app.arena, target.item);
    try app.commit();
    if (app.session) |session| if (request) |own| session.addTold(own.id) catch {};
    try printDone(app, if (is_cancelled) "Cancelled the request for" else "Asked an agent to look at", target);
}

fn onlyItem(args: *Args) !u32 {
    const target = nextTarget(args);
    if (target.comment != null) args.fail();
    if (args.next()) |extra| args.unexpected(extra);
    return target.item;
}

fn edit(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    var title: ?[]const u8 = null;
    var body: ?[]const u8 = null;
    var issue_type: ?[]const u8 = null;
    var branch: ?[]const u8 = null;
    var base: ?[]const u8 = null;
    var links: issue_cmd.Links = .{};
    while (args.next()) |arg| {
        if (try links.take(app, args, arg)) continue;
        if (args.option(arg, "--title")) |value| {
            title = value;
        } else if (args.option(arg, "--body")) |value| {
            body = value;
        } else if (args.option(arg, "--type")) |value| {
            issue_type = value;
        } else if (args.option(arg, "--branch")) |value| {
            branch = value;
        } else if (args.option(arg, "--base")) |value| {
            base = value;
        } else args.unexpected(arg);
    }
    if (title == null and body == null and issue_type == null and branch == null and base == null and links.isEmpty()) args.fail();

    try app.begin();
    if (target.comment) |number| {
        if (title != null) app.fail("a comment has no title", .{});
        if (issue_type != null) app.fail("a comment has no type", .{});
        if (branch != null or base != null) app.fail("a comment has no branch", .{});
        if (!links.isEmpty()) app.fail("a comment has no dependencies, related issues, parent, sub-issues or labels", .{});
        try comments.edit(&app.db, app.arena, target.item, number, body orelse args.fail(), null, app.by);
    } else {
        if (issue_type) |name| try issues.setType(&app.db, app.arena, target.item, try issues.IssueType.parse(&app.db, name), app.by);
        try links.apply(app, target.item);
        if (branch) |name| try creating.setBranch(app, target.item, name);
        if (base) |name| try creating.setBase(app, target.item, name);
        if (title != null or body != null) try items.edit(&app.db, app.arena, target.item, .{ .title = title, .body = body }, app.by);
    }
    try app.commit();
    try printDone(app, "Updated", target);
    try links.print(app, target.item);
    if (branch) |name| try app.warnUncommitted(name);
    if (base != null) {
        proposal_mod.startAgain(app, target.item);
    } else if (branch != null) proposal_mod.startTriggers(app, target.item, .proposal, null);
}

fn printDone(app: *App, done: []const u8, target: Target) !void {
    if (target.comment) |number| {
        try app.print("{s} #{d}.{d}\n", .{ done, target.item, number });
    } else {
        try app.print("{s} #{d}\n", .{ done, target.item });
    }
}

fn comment(app: *App, args: *Args) !void {
    const id = nextTarget(args);
    if (id.comment != null) app.fail("to answer a comment, use `lh comment reply`", .{});
    var body: ?[]const u8 = null;
    var at: ?[]const u8 = null;
    var category: ?[]const u8 = null;
    while (args.next()) |arg| {
        if (args.option(arg, "--at")) |value| {
            at = value;
        } else if (args.option(arg, "--category")) |value| {
            category = value;
        } else if (body == null) {
            body = arg;
        } else args.unexpected(arg);
    }
    const text = body orelse args.fail();

    try app.begin();
    const head = try app.headOf(id.item);
    var new: comments.New = .{ .body = text, .category = category, .commit = head };
    if (at) |location_text| {
        const commit = head orelse app.fail("--at needs a proposal with a branch", .{});
        const location = args_mod.parseLocation(location_text) orelse app.fail("--at must be <path> or <path>:<line>: {s}", .{location_text});
        const path = try repositoryPath(app, location.path);
        try app.checkPlace(commit, path, location.line);
        new.path = path;
        new.line = location.line;
    }
    const number = try comments.add(&app.db, app.arena, id.item, new, app.by);
    try app.commit();
    try app.print("Added #{d}.{d}\n", .{ id.item, number });
    try warnUncommitted(app, id.item);
}

fn warnUncommitted(app: *App, id: u32) !void {
    const item = try items.get(&app.db, app.arena, id);
    if (item.kind == .issue or item.state == .closed) return;
    const proposal = try db_mod.proposals.get(&app.db, app.arena, id);
    if (proposal.branch) |branch| try app.warnUncommitted(branch);
}

/// `path` as git names it. A relative one is taken from where lh was started.
fn repositoryPath(app: *App, path: []const u8) ![]const u8 {
    const top = std.mem.trim(u8, try git.runOrFail(app.arena, app.io, &.{ "rev-parse", "--show-toplevel" }), " \r\n");
    const full = try paths.fromInvocation(app.arena, path);
    const relative = try std.fs.path.relativeAllocPosix(app.arena, paths.invocation_dir, top, full);
    if (relative.len == 0 or std.mem.eql(u8, relative, "..") or std.mem.startsWith(u8, relative, "../")) {
        app.fail("{s} is outside the repository", .{path});
    }
    return relative;
}

fn reply(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    const parent = target.comment orelse args.fail();
    const text = args.next() orelse args.fail();
    if (args.next()) |extra| args.unexpected(extra);

    try app.begin();
    const new: comments.New = .{ .body = text, .parent = parent, .commit = try app.headOf(target.item) };
    const number = try comments.add(&app.db, app.arena, target.item, new, app.by);
    try app.commit();
    try app.print("Added #{d}.{d}\n", .{ target.item, number });
}

fn delete(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    if (args.next()) |extra| args.unexpected(extra);

    try app.begin();
    const item = try items.get(&app.db, app.arena, target.item);
    if (target.comment) |number| {
        try comments.delete(&app.db, app.arena, target.item, number, app.by);
    } else {
        try items.delete(&app.db, app.arena, target.item, try app.commitsOfItem(target.item), app.by);
    }
    try app.commit();
    try printDone(app, "Deleted", target);
    if (target.comment == null and item.kind == .proposal and item.state == .open) {
        proposal_mod.startTriggers(app, target.item, .closed, null);
    }
}

fn showHistory(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    if (args.restIsJson()) return print_json.answer(app, try items_view.listRevisions(app, target.item, target.comment));

    const revisions = if (target.comment) |number|
        try comments.listRevisions(&app.db, app.arena, target.item, number)
    else
        try items.listRevisions(&app.db, app.arena, target.item);
    if (revisions.len == 0) {
        _ = try items.get(&app.db, app.arena, target.item);
        return printDone(app, "No edits of", target);
    }
    for (revisions) |revision| {
        try app.print("Until {s}, changed by {s}", .{ &show_mod.localTime(app, revision.replaced_at), revision.replaced_by.name });
        if (revision.title) |title| try app.print("  {s}", .{title});
        try cli.write(app.io, "\n\n");
        try cli.write(app.io, revision.body);
        try cli.write(app.io, "\n\n");
    }
}

fn resolve(app: *App, args: *Args, is_resolved: bool) !void {
    var targets: std.ArrayList(Target) = .empty;
    var note: ?[]const u8 = null;
    while (args.next()) |arg| {
        if (is_resolved) {
            if (args.option(arg, "--note")) |value| {
                note = value;
                continue;
            }
        }
        const target = args_mod.parseTarget(arg) orelse args.unexpected(arg);
        if (target.comment == null) args.unexpected(arg);
        try targets.append(app.arena, target);
    }
    if (targets.items.len == 0) args.fail();

    try app.begin();
    for (targets.items) |target| {
        const number = target.comment orelse unreachable; // checked above
        const head = try app.headOf(target.item);
        if (note) |text| {
            _ = try comments.add(&app.db, app.arena, target.item, .{ .body = text, .parent = number, .commit = head }, app.by);
        }
        try comments.setResolved(&app.db, app.arena, target.item, number, is_resolved, head, app.by);
    }
    try app.commit();
    for (targets.items) |target| try printDone(app, if (is_resolved) "Resolved" else "Opened", target);
}

fn react(app: *App, args: *Args) !void {
    const target = nextTarget(args);
    var kind: ?items.ReactionKind = null;
    var is_removed = false;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--remove")) {
            is_removed = true;
        } else if (kind == null) {
            kind = parseReaction(arg) orelse args.unexpected(arg);
        } else args.unexpected(arg);
    }
    const chosen = kind orelse args.fail();

    var is_changed = true;
    try app.begin();
    if (is_removed) {
        is_changed = try items.unreact(&app.db, app.arena, target.item, target.comment, chosen, app.by);
    } else try items.react(&app.db, app.arena, target.item, target.comment, chosen, app.by);
    try app.commit();
    const done = if (!is_changed) "No change: you have no such reaction on" else if (is_removed) "Removed your reaction from" else "Reacted to";
    try printDone(app, done, target);
}

/// What linking two items, or removing their link, did.
pub fn printLink(app: *App, is_linked: bool, id: u32, other: u32, is_changed: bool) !void {
    if (!is_changed) return app.print("No change: #{d} and #{d} are not linked\n", .{ id, other });
    try app.print("{s} #{d} and #{d}\n", .{ if (is_linked) "Linked" else "Unlinked", id, other });
}

fn parseReaction(text: []const u8) ?items.ReactionKind {
    if (std.mem.eql(u8, text, "not-sure")) return .not_sure;
    const kind = std.meta.stringToEnum(items.ReactionKind, text) orelse return null;
    return if (kind == .not_sure) null else kind;
}

fn close(app: *App, id: u32) !void {
    try app.begin();
    try items.close(&app.db, app.arena, id, try app.commitsOfItem(id), app.by);
    try app.commit();
    try app.print("Closed #{d}\n", .{id});
    if ((try items.get(&app.db, app.arena, id)).kind == .proposal) proposal_mod.startTriggers(app, id, .closed, null);
}

fn reopen(app: *App, id: u32) !void {
    try app.begin();
    const item = try items.get(&app.db, app.arena, id);
    switch (item.kind) {
        .issue => {
            if (item.mark == .blocked) app.fail("#{d} is blocked, not closed: use `lh issue unblock {d}`", .{ id, id });
            try db_mod.issues.reopen(&app.db, app.arena, id, app.by);
        },
        .proposal => try creating.reopenProposal(app, id),
    }
    try app.commit();
    try app.print("Reopened #{d}\n", .{id});
}

test parseReaction {
    try std.testing.expectEqual(.not_sure, parseReaction("not-sure"));
    try std.testing.expectEqual(.done, parseReaction("done"));
    try std.testing.expectEqual(null, parseReaction("not_sure"));
    try std.testing.expectEqual(null, parseReaction("+1"));
}
