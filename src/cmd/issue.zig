const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const creating = @import("../lib/creating.zig");
const db_mod = @import("../lib/db.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const item_cmd = @import("item.zig");
const lists = @import("../api/lists.zig");
const paths = @import("../lib/paths.zig");
const print_json = @import("print_json.zig");
const refs = @import("../lib/refs.zig");
const web = @import("../lib/web.zig");

const Args = args_mod.Args;
const Writer = std.Io.Writer;
const issues = db_mod.issues;
const items = db_mod.items;
const labels = db_mod.labels;

pub const usage =
    \\Usage: lh issue <subcommand> [args]
    \\
    \\Plan:
    \\  create <title> [--body <text>] [--type <type>] [--label <name>]...
    \\         [--depends <ids>] [--parent <id>] [--slug <slug>]
    \\                       Create an issue. No branch is made. --type: see
    \\                       below. --label: see below; repeat it for more.
    \\                       --depends 3,5: it waits for #3 and #5. --parent 3:
    \\                       it is a sub-issue of #3. --slug: the branch name
    \\                       part (default: made from the title)
    \\  create --file <path> [--type <type>] [--label <name>]... [--depends <ids>]
    \\         [--parent <id>] [--slug <slug>]
    \\                       Create an issue from a Markdown file (see below)
    \\  import [--dry-run] <file>...
    \\                       Create one issue per Markdown file. --dry-run lists
    \\                       them instead
    \\
    \\Work:
    \\  start <id> [--branch <name>] [--from <branch>] [--worktree]
    \\                       Create a branch for the issue from base_branch (or
    \\                       <branch>) and switch to it. If the issue has branches,
    \\                       switch to the newest one; --branch makes another.
    \\                       Stops if tracked files have uncommitted changes or a
    \\                       dependency is open. --worktree: put the branch in a
    \\                       worktree under .localhub/worktrees/ and print its path
    \\  link <id> <branch> [--base <branch>]
    \\                       Make an existing branch a branch of the issue
    \\  unlink <id> <branch> Take a branch off the issue. The branch is kept
    \\  block <id> <reason>  Mark an open issue as blocked: it cannot go on
    \\  unblock <id>         Take the blocked mark off
    \\
    \\Look:
    \\  list [--state open|closed|all] [--type <type>] [--label <name>]...
    \\                           Open issues, blocked ones included ("waits for
    \\                           #N" while a dependency is open, "under #N" for
    \\                           a sub-issue). --state: those
    \\                           in that state. --type: only that type, or
    \\                           `none` for issues without one. --label: only
    \\                           issues with all the labels given. --json: as
    \\                           JSON. --web: in the browser, while `lh serve`
    \\                           runs
    \\
    \\Shared with proposals (`lh issue <verb> --help` for each):
    \\  show <id> [--json | --web]
    \\                       The issue with its comments, branches and events
    \\  edit <id> [--title <title>] [--body <text>] [--type <type>]
    \\       [--add-depends <ids>] [--remove-depends <ids>]
    \\       [--add-related <ids>] [--remove-related <ids>]
    \\       [--add-label <name>]... [--remove-label <name>]...
    \\       [--parent <id>] [--add-sub-issue <ids>] [--remove-sub-issue <ids>]
    \\                       Change its title, text or type ("" for none).
    \\                       --add-depends 3,5: it waits for #3 and #5.
    \\                       --add-related: link related issues; neither waits
    \\                       for the other. --add-label: a new name makes a
    \\                       label; repeat it for more. --parent 3: put it under
    \\                       #3 ("" for none). --add-sub-issue 6,7: put #6 and
    \\                       #7 under it, from under another parent too.
    \\                       --remove-*: take them off
    \\  close <id>, reopen <id>, delete <id>, history <id>
    \\
    \\Comments go with `lh comment`.
    \\
    \\Types: an issue has one, or none until it is classified.
    \\  bug         something does not work as it should; finding the cause too
    \\  feature     new or changed behavior, including making it faster
    \\  refactor    a change of the code that keeps the behavior
    \\  docs        writing down what was decided
    \\  design      deciding how to do something
    \\  test        adding or fixing tests
    \\  chore       dependencies, CI, build scripts, the environment
    \\  research    gathering information
    \\  appearance  only how it looks changes, not what it does
    \\
    \\Labels: names of your own to group issues, any number per issue. A name
    \\has up to 16 characters; spaces around it are dropped and case does not
    \\matter. A new name makes a label with a color of its own. `lh label`
    \\renames, recolors and deletes them.
    \\
    \\Markdown files: the first line "# Title" is the title. Lines right after
    \\it may set "type: bug", "depends: 3,5", "parent: 3" and "slug: email-limit";
    \\the rest is the body.
    \\
    \\Sub-issues: an issue has at most one parent and any number of sub-issues.
    \\Nothing else follows from it: closing all sub-issues does not close the
    \\parent, and a blocked one does not block the other. A parent with
    \\sub-issues cannot be deleted.
    \\
;

const Subcommand = enum { create, import, start, link, unlink, block, unblock, list };

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    if (item_cmd.sharedCommand(list_args[0])) |command| return item_cmd.runIn(app, command, .issue, list_args[1..]);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown issue subcommand: {s} (run `lh issue --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .create => "lh issue create <title> [--body <text>] [--type <type>] [--label <name>]... [--depends <ids>] [--parent <id>] [--slug <slug>] | --file <path> [...]",
        .import => "lh issue import [--dry-run] <file>...",
        .start => "lh issue start <id> [--branch <name>] [--from <branch>] [--worktree]",
        .link => "lh issue link <id> <branch> [--base <branch>]",
        .unlink => "lh issue unlink <id> <branch>",
        .block => "lh issue block <id> <reason>",
        .unblock => "lh issue unblock <id>",
        .list => "lh issue list [--state open|closed|all] [--type <type>] [--label <name>]... [--json | --web]",
    } };
    switch (sub) {
        .create => try create(app, &args),
        .import => try import(app, &args),
        .start => try start(app, &args),
        .link => try link(app, &args),
        .unlink => try unlink(app, &args),
        .block => try block(app, &args),
        .unblock => try unblock(app, &args),
        .list => try list(app, &args),
    }
}

fn nextId(args: *Args) u32 {
    const text = args.next() orelse args.fail();
    const target = args_mod.parseTarget(text) orelse args.unexpected(text);
    if (target.comment != null) args.unexpected(text);
    return target.item;
}

// ---- Create and import ----

/// An issue to create, as given on the command line or in a file.
const Draft = struct {
    title: []const u8,
    body: []const u8 = "",
    /// Dependencies as written, such as "3,5".
    depends: ?[]const u8 = null,
    /// The parent as written, such as "3".
    parent: ?[]const u8 = null,
    slug: ?[]const u8 = null,
    /// The type as written, such as "bug".
    type: ?[]const u8 = null,
};

fn create(app: *App, args: *Args) !void {
    var title: ?[]const u8 = null;
    var body: ?[]const u8 = null;
    var file: ?[]const u8 = null;
    var depends: ?[]const u8 = null;
    var parent: ?[]const u8 = null;
    var slug: ?[]const u8 = null;
    var issue_type: ?[]const u8 = null;
    var label_names: std.ArrayList([]const u8) = .empty;
    while (args.next()) |arg| {
        if (args.option(arg, "--body")) |value| {
            body = value;
        } else if (args.option(arg, "--file")) |value| {
            file = value;
        } else if (args.option(arg, "--type")) |value| {
            issue_type = value;
        } else if (args.option(arg, "--label")) |value| {
            try label_names.append(app.arena, value);
        } else if (args.option(arg, "--depends")) |value| {
            depends = value;
        } else if (args.option(arg, "--parent")) |value| {
            parent = value;
        } else if (args.option(arg, "--slug")) |value| {
            slug = value;
        } else if (title == null and !args_mod.isOption(arg)) {
            title = arg;
        } else args.unexpected(arg);
    }

    var draft: Draft = if (file) |path| blk: {
        if (title != null or body != null) app.fail("--file gives the title and the body; do not pass them too", .{});
        break :blk try readDraft(app, path);
    } else .{ .title = title orelse args.fail(), .body = body orelse "" };
    if (depends) |ids| draft.depends = ids;
    if (parent) |text| draft.parent = text;
    if (slug) |text| draft.slug = text;
    if (issue_type) |name| draft.type = name;

    try app.begin();
    const id = try add(app, draft);
    const added = try labels.add(&app.db, app.arena, id, label_names.items, app.by);
    try app.commit();
    try printCreated(app, id, draft);
    if (added.len > 0) try app.print("  labels: {s}\n", .{try joinNames(app, added)});
}

fn joinNames(app: *App, found: []const labels.Label) ![]const u8 {
    const names = try app.arena.alloc([]const u8, found.len);
    for (found, names) |label, *name| name.* = label.name;
    return std.mem.join(app.arena, ", ", names);
}

fn add(app: *App, draft: Draft) !u32 {
    const depends = draft.depends orelse "";
    return creating.createIssue(app, .{
        .title = draft.title,
        .body = draft.body,
        .slug = draft.slug,
        .depends_on = try args_mod.parseIds(app.arena, depends) orelse app.fail("invalid issue numbers: {s}", .{depends}),
        .issue_type = try issues.IssueType.parse(&app.db, draft.type orelse ""),
        .parent = parseParent(app, draft.parent orelse ""),
    });
}

/// "3" or "#3" as a number; "" as null, for none.
fn parseParent(app: *App, text: []const u8) ?u32 {
    const trimmed = std.mem.trim(u8, text, " \t#");
    if (trimmed.len == 0) return null;
    return args_mod.parseNumber(trimmed) orelse app.fail("invalid issue number: {s}", .{text});
}

fn printCreated(app: *App, id: u32, draft: Draft) !void {
    app.noteWork(&.{id});
    try app.print("Created issue #{d}: {s}\n", .{ id, std.mem.trim(u8, draft.title, " \t") });
    if (draft.type) |name| if (name.len > 0) try app.print("  type: {s}\n", .{name});
    try printDependencies(app, draft);
}

fn printDependencies(app: *App, draft: Draft) !void {
    if (draft.depends) |depends| if (depends.len > 0) try app.print("  depends on: {s}\n", .{depends});
    if (parseParent(app, draft.parent orelse "")) |parent| try app.print("  parent: #{d}\n", .{parent});
}

fn import(app: *App, args: *Args) !void {
    var is_dry_run = false;
    var drafts: std.ArrayList(Draft) = .empty;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--dry-run")) {
            is_dry_run = true;
        } else if (args_mod.isOption(arg)) {
            args.unexpected(arg);
        } else try drafts.append(app.arena, try readDraft(app, arg));
    }
    if (drafts.items.len == 0) args.fail();

    // All or none: a file may depend on the ones before it.
    try app.begin();
    const ids = try app.arena.alloc(u32, drafts.items.len);
    for (drafts.items, ids) |draft, *id| id.* = try add(app, draft);
    if (is_dry_run) {
        app.db.rollback();
        try app.print("Dry run: nothing is created.\n", .{});
    } else try app.commit();
    for (drafts.items, ids) |draft, id| {
        if (!is_dry_run) {
            try printCreated(app, id, draft);
            continue;
        }
        const slug = try creating.slugOf(app, .{ .title = draft.title, .slug = draft.slug });
        try app.print("#{d}  {s}\n  branch: feature/issue-{d}-{s}\n", .{ id, draft.title, id, slug });
        try printDependencies(app, draft);
    }
}

fn readDraft(app: *App, path: []const u8) !Draft {
    const full = try paths.fromInvocation(app.arena, path);
    const content = std.Io.Dir.cwd().readFileAlloc(app.io, full, app.arena, .limited(1 << 20)) catch |err|
        app.fail("cannot read {s}: {t}", .{ path, err });
    return parseDraft(content) orelse app.fail("{s}: the first line must be \"# Title\"; nothing was created", .{path});
}

/// The title is the first line that is not blank, "# Title". The lines right after
/// it may be "type: ...", "depends: ...", "parent: ..." and "slug: ..."; the rest
/// is the body.
fn parseDraft(content: []const u8) ?Draft {
    var lines: LineReader = .{ .rest = content };
    const first = lines.nextNonBlank() orelse return null;
    if (!std.mem.startsWith(u8, first, "# ")) return null;
    const title = std.mem.trim(u8, first[2..], " \t");
    if (title.len == 0) return null;

    var draft: Draft = .{ .title = title };
    while (true) {
        const before = lines.rest;
        const line = lines.nextNonBlank() orelse break;
        if (valueOf(line, "depends:")) |value| {
            draft.depends = value;
        } else if (valueOf(line, "parent:")) |value| {
            draft.parent = value;
        } else if (valueOf(line, "slug:")) |value| {
            draft.slug = value;
        } else if (valueOf(line, "type:")) |value| {
            draft.type = value;
        } else {
            lines.rest = before;
            break;
        }
    }
    draft.body = std.mem.trim(u8, lines.rest, " \t\r\n");
    return draft;
}

const LineReader = struct {
    rest: []const u8,

    /// The next line that is not blank, trimmed.
    fn nextNonBlank(self: *LineReader) ?[]const u8 {
        while (self.rest.len > 0) {
            const end = std.mem.findScalar(u8, self.rest, '\n') orelse self.rest.len;
            const line = std.mem.trim(u8, self.rest[0..end], " \t\r");
            self.rest = self.rest[@min(end + 1, self.rest.len)..];
            if (line.len > 0) return line;
        }
        return null;
    }
};

fn valueOf(line: []const u8, key: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, line, key)) std.mem.trim(u8, line[key.len..], " \t") else null;
}

// ---- Change ----

/// The dependencies, related issues, parent, sub-issues and labels that
/// `lh issue edit` adds and removes, and what that did.
pub const Links = struct {
    add_depends: std.ArrayList(u32) = .empty,
    remove_depends: std.ArrayList(u32) = .empty,
    add_related: std.ArrayList(u32) = .empty,
    remove_related: std.ArrayList(u32) = .empty,
    /// Null: not given; then null inside: take it from under its parent.
    parent: ??u32 = null,
    add_sub_issues: std.ArrayList(u32) = .empty,
    remove_sub_issues: std.ArrayList(u32) = .empty,
    add_labels: std.ArrayList([]const u8) = .empty,
    remove_labels: std.ArrayList([]const u8) = .empty,
    is_dependency_removed: []bool = &.{},
    is_unrelated: []bool = &.{},
    parent_before: ?u32 = null,
    /// The parent each added sub-issue had.
    sub_issue_parents: []?u32 = &.{},
    is_sub_issue_removed: []bool = &.{},
    labeled: []const labels.Label = &.{},
    unlabeled: []const labels.Label = &.{},

    /// Takes `arg` and its value if it is one of the options; returns whether it was.
    pub fn take(links: *Links, app: *App, args: *Args, arg: []const u8) !bool {
        if (args.option(arg, "--add-depends")) |value| return appendIds(app, args, &links.add_depends, value);
        if (args.option(arg, "--remove-depends")) |value| return appendIds(app, args, &links.remove_depends, value);
        if (args.option(arg, "--add-related")) |value| return appendIds(app, args, &links.add_related, value);
        if (args.option(arg, "--remove-related")) |value| return appendIds(app, args, &links.remove_related, value);
        if (args.option(arg, "--add-sub-issue")) |value| return appendIds(app, args, &links.add_sub_issues, value);
        if (args.option(arg, "--remove-sub-issue")) |value| return appendIds(app, args, &links.remove_sub_issues, value);
        if (args.option(arg, "--parent")) |value| {
            links.parent = parseParent(app, value);
        } else if (args.option(arg, "--add-label")) |value| {
            try links.add_labels.append(app.arena, value);
        } else if (args.option(arg, "--remove-label")) |value| {
            try links.remove_labels.append(app.arena, value);
        } else return false;
        return true;
    }

    pub fn isEmpty(links: Links) bool {
        return links.add_depends.items.len == 0 and links.remove_depends.items.len == 0 and
            links.add_related.items.len == 0 and links.remove_related.items.len == 0 and
            links.parent == null and links.add_sub_issues.items.len == 0 and links.remove_sub_issues.items.len == 0 and
            links.add_labels.items.len == 0 and links.remove_labels.items.len == 0;
    }

    /// Removals go first, so that one call can move a link.
    pub fn apply(links: *Links, app: *App, id: u32) !void {
        links.is_dependency_removed = try app.arena.alloc(bool, links.remove_depends.items.len);
        for (links.remove_depends.items, links.is_dependency_removed) |other, *removed| {
            removed.* = try issues.removeDependency(&app.db, app.arena, id, other, app.by);
        }
        for (links.add_depends.items) |other| try issues.addDependency(&app.db, app.arena, id, other, app.by);
        links.is_unrelated = try app.arena.alloc(bool, links.remove_related.items.len);
        for (links.remove_related.items, links.is_unrelated) |other, *removed| {
            removed.* = try issues.unrelate(&app.db, app.arena, id, other, app.by);
        }
        for (links.add_related.items) |other| try issues.relate(&app.db, app.arena, id, other, app.by);
        links.is_sub_issue_removed = try app.arena.alloc(bool, links.remove_sub_issues.items.len);
        for (links.remove_sub_issues.items, links.is_sub_issue_removed) |child, *removed| {
            removed.* = try issues.removeSubIssue(&app.db, app.arena, id, child, app.by);
        }
        if (links.parent) |parent| links.parent_before = try issues.setParent(&app.db, app.arena, id, parent, app.by);
        links.sub_issue_parents = try app.arena.alloc(?u32, links.add_sub_issues.items.len);
        for (links.add_sub_issues.items, links.sub_issue_parents) |child, *before| {
            before.* = try issues.setParent(&app.db, app.arena, child, id, app.by);
        }
        if (links.remove_labels.items.len > 0) links.unlabeled = try labels.remove(&app.db, app.arena, id, links.remove_labels.items, app.by);
        if (links.add_labels.items.len > 0) links.labeled = try labels.add(&app.db, app.arena, id, links.add_labels.items, app.by);
    }

    pub fn print(links: Links, app: *App, id: u32) !void {
        if (links.isEmpty()) return;
        app.noteWork(&.{id});
        for (links.remove_depends.items, links.is_dependency_removed) |other, removed| {
            if (!removed) {
                try app.print("No change: #{d} does not depend on #{d}\n", .{ id, other });
            } else try app.print("#{d} no longer depends on #{d}\n", .{ id, other });
        }
        for (links.add_depends.items) |other| try app.print("#{d} depends on #{d}\n", .{ id, other });
        for (links.remove_related.items, links.is_unrelated) |other, removed| try item_cmd.printLink(app, false, id, other, removed);
        for (links.add_related.items) |other| try item_cmd.printLink(app, true, id, other, true);
        for (links.remove_sub_issues.items, links.is_sub_issue_removed) |child, removed| {
            if (!removed) {
                try app.print("No change: #{d} is not under #{d}\n", .{ child, id });
            } else try app.print("#{d} is no longer under #{d}\n", .{ child, id });
        }
        if (links.parent) |parent| try printParent(app, id, links.parent_before, parent);
        for (links.add_sub_issues.items, links.sub_issue_parents) |child, before| try printParent(app, child, before, id);
        if (links.unlabeled.len > 0) try app.print("Unlabeled #{d}: {s}\n", .{ id, try joinNames(app, links.unlabeled) });
        if (links.labeled.len > 0) try app.print("Labeled #{d}: {s}\n", .{ id, try joinNames(app, links.labeled) });
    }
};

/// How the parent of `id` went from `before` to `after`.
fn printParent(app: *App, id: u32, before: ?u32, after: ?u32) !void {
    if (before == after) {
        if (after) |parent| return app.print("No change: #{d} is under #{d} already\n", .{ id, parent });
        return app.print("No change: #{d} has no parent\n", .{id});
    }
    const parent = after orelse {
        if (before) |old| try app.print("#{d} is no longer under #{d}\n", .{ id, old });
        return;
    };
    if (before) |old| return app.print("Moved #{d} from under #{d} to under #{d}\n", .{ id, old, parent });
    try app.print("#{d} is under #{d}\n", .{ id, parent });
}

fn appendIds(app: *App, args: *Args, all: *std.ArrayList(u32), text: []const u8) !bool {
    const ids = try args_mod.parseIds(app.arena, text) orelse args.unexpected(text);
    if (ids.len == 0) args.unexpected(text);
    try all.appendSlice(app.arena, ids);
    return true;
}

fn block(app: *App, args: *Args) !void {
    const id = nextId(args);
    const reason = args.next() orelse args.fail();
    if (args.next()) |extra| args.unexpected(extra);
    try app.begin();
    try issues.block(&app.db, app.arena, id, reason, app.by);
    try app.commit();
    try app.print("Blocked #{d}\n", .{id});
}

fn unblock(app: *App, args: *Args) !void {
    const id = nextId(args);
    if (args.next()) |extra| args.unexpected(extra);
    try app.begin();
    try issues.unblock(&app.db, app.arena, id, app.by);
    try app.commit();
    try app.print("Unblocked #{d}\n", .{id});
}

// ---- Branches ----

fn start(app: *App, args: *Args) !void {
    const id = nextId(args);
    var name: ?[]const u8 = null;
    var from: ?[]const u8 = null;
    var uses_worktree = false;
    while (args.next()) |arg| {
        if (args.option(arg, "--branch")) |value| {
            name = value;
        } else if (args.option(arg, "--from")) |value| {
            from = value;
        } else if (args_mod.isFlag(arg, "--worktree")) {
            uses_worktree = true;
        } else args.unexpected(arg);
    }

    try app.begin();
    const item = try items.getLiveOf(&app.db, app.arena, id, .issue);
    if (item.state != .open) app.fail("#{d} is {t}", .{ id, item.state });
    for (try issues.listDependencies(&app.db, app.arena, id)) |other| {
        if (other.state != .closed) app.fail("#{d} waits for #{d} {s}; close that first", .{ id, other.id, other.title });
    }

    const recorded = try issues.listBranches(&app.db, app.arena, id);
    const branch = name orelse if (recorded.len > 0)
        recorded[recorded.len - 1].name
    else
        try std.fmt.allocPrint(app.arena, "feature/issue-{d}-{s}", .{ id, (try issues.get(&app.db, app.arena, id)).slug });
    if (!try git.isValidBranchName(app.arena, app.io, branch)) app.fail("invalid branch name: {s}", .{branch});
    const exists = try git.branchExists(app.arena, app.io, branch);
    if (exists and from != null) app.fail("{s} already exists; --from only applies when it is created", .{branch});
    const base = for (recorded) |known| {
        if (exists and std.mem.eql(u8, known.name, branch)) break known.base;
    } else from orelse try app.baseBranch();
    if (!exists) try checkBranch(app, base);

    try issues.addBranch(&app.db, app.arena, id, .{ .name = branch, .base = base }, app.by);
    if (uses_worktree) try addWorktree(app, branch, base, exists) else try switchTo(app, branch, base, exists);
    try app.commit();
}

fn switchTo(app: *App, branch: []const u8, base: []const u8, exists: bool) !void {
    if (try git.hasTrackedChanges(app.arena, app.io)) {
        app.fail("commit or stash your changes first: lh issue start switches to {s} (or use --worktree)", .{branch});
    }
    if (exists) {
        try gitOrFail(app, &.{ "switch", branch });
        try app.print("Switched to {s}\n", .{branch});
    } else {
        try gitOrFail(app, &.{ "switch", "-c", branch, base });
        try app.print("Created branch {s} from {s} and switched to it\n", .{ branch, base });
    }
}

fn checkBranch(app: *App, branch: []const u8) !void {
    if (!try git.isValidBranchName(app.arena, app.io, branch) or !try git.branchExists(app.arena, app.io, branch)) {
        app.fail("branch {s} does not exist or has no commits", .{branch});
    }
}

fn gitOrFail(app: *App, args: []const []const u8) !void {
    const result = try git.run(app.arena, app.io, args);
    if (!result.success()) app.fail("git {s} failed: {s}", .{ args[0], std.mem.trim(u8, result.stderr, " \r\n") });
}

/// Puts the branch in a worktree under .localhub/worktrees/, or finds the one it
/// is in, and prints its path.
fn addWorktree(app: *App, branch: []const u8, base: []const u8, exists: bool) !void {
    if (try git.worktreeOf(app.arena, app.io, branch)) |existing| {
        return app.print("{s} is checked out in {s}\ncd {s}\n", .{ branch, existing, existing });
    }
    // feature/issue-1-add-login -> .localhub/worktrees/issue-1-add-login
    const short = if (std.mem.startsWith(u8, branch, "feature/")) branch["feature/".len..] else branch;
    const name = try app.arena.dupe(u8, short);
    std.mem.replaceScalar(u8, name, '/', '-');
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    const path = try std.fs.path.join(app.arena, &.{ root, paths.worktrees_dir, name });
    if (files.exists(app.io, path)) app.fail("{s} already exists but is not a worktree of {s}", .{ path, branch });

    if (exists) {
        try gitOrFail(app, &.{ "worktree", "add", path, branch });
        try app.print("Checked out {s} in {s}\ncd {s}\n", .{ branch, path, path });
    } else {
        try gitOrFail(app, &.{ "worktree", "add", "-b", branch, path, base });
        try app.print("Created branch {s} from {s} in {s}\ncd {s}\n", .{ branch, base, path, path });
    }
}

fn link(app: *App, args: *Args) !void {
    const id = nextId(args);
    const branch = args.next() orelse args.fail();
    var base: ?[]const u8 = null;
    while (args.next()) |arg| base = args.option(arg, "--base") orelse args.unexpected(arg);
    const base_branch = base orelse try app.baseBranch();
    try checkBranch(app, branch);
    try checkBranch(app, base_branch);

    try app.begin();
    try issues.addBranch(&app.db, app.arena, id, .{ .name = branch, .base = base_branch }, app.by);
    try app.commit();
    try app.print("{s} is a branch of #{d} (base {s})\n", .{ branch, id, base_branch });
}

fn unlink(app: *App, args: *Args) !void {
    const id = nextId(args);
    const branch = args.next() orelse args.fail();
    if (args.next()) |extra| args.unexpected(extra);
    try app.begin();
    try issues.removeBranch(&app.db, app.arena, id, branch, app.by);
    try app.commit();
    try app.print("{s} is no longer a branch of #{d}\n", .{ branch, id });
}

// ---- List ----

fn list(app: *App, args: *Args) !void {
    var shown: items.StateFilter = .open;
    var is_json = false;
    var issue_type: ?[]const u8 = null;
    var label_names: std.ArrayList([]const u8) = .empty;
    var page: web.Options = .{};
    while (args.next()) |arg| {
        if (args.enumOption(items.StateFilter, arg, "--state")) |value| {
            shown = value;
        } else if (args_mod.isFlag(arg, "--json")) {
            is_json = true;
        } else if (args.option(arg, "--type")) |value| {
            issue_type = value;
        } else if (args.option(arg, "--label")) |value| {
            try label_names.append(app.arena, value);
        } else if (!page.take(arg)) args.unexpected(arg);
    }
    page.check(app.io);
    // "none" is how the pages and the JSON name issues without a type.
    const type_filter: ?[]const u8 = if (issue_type) |name|
        if (std.mem.eql(u8, name, "none")) "none" else if (try issues.IssueType.parse(&app.db, name)) |kind| @tagName(kind) else "none"
    else
        null;
    if (page.web) {
        var path: std.Io.Writer.Allocating = .init(app.arena);
        try path.writer.print("/issues?state={t}", .{shown});
        if (type_filter) |name| try path.writer.print("&type={s}", .{name});
        for (label_names.items) |name| {
            try path.writer.writeAll("&label=");
            try refs.writeEncoded(&path.writer, name);
        }
        return web.open(app, path.written(), page);
    }
    if (is_json) return print_json.all(app, lists.listIssues, .{
        .state = shown,
        .issue_type = type_filter orelse "",
        .labels = label_names.items,
    });
    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    try writeList(app, &stdout.interface, shown, .{ .issue_type = type_filter, .labels = label_names.items });
    try stdout.interface.flush();
}

pub const Filter = struct {
    /// A type, or "none" for issues without one. Null: any.
    issue_type: ?[]const u8 = null,
    /// Only issues that have all of these.
    labels: []const []const u8 = &.{},
};

/// One "#1    open     Title  [bug]  {ui, 設計}  (under #2)  (waits for #3)" line per
/// issue in `shown` that `filter` lets through.
pub fn writeList(app: *App, w: *Writer, shown: items.StateFilter, filter: Filter) !void {
    const all = try issues.list(&app.db, app.arena);
    std.mem.reverse(issues.Summary, all);
    const all_labels = try labels.ofIssues(&app.db, app.arena);
    const waits = try issues.listWaits(&app.db, app.arena);
    for (all) |issue| {
        if (!shown.matches(issue.state)) continue;
        const type_name = if (issue.issue_type) |kind| @tagName(kind) else "none";
        if (filter.issue_type) |wanted| if (!std.mem.eql(u8, wanted, type_name)) continue;
        var names: std.ArrayList([]const u8) = .empty;
        for (all_labels) |label| if (label.issue_id == issue.id) try names.append(app.arena, label.name);
        if (!hasAll(names.items, filter.labels)) continue;
        const blocked_by = try issues.blockersOf(app.arena, waits, issue.id);
        const state = if (issue.blocked_reason) |reason|
            try std.fmt.allocPrint(app.arena, "open (blocked: {s})", .{reason})
        else if (blocked_by.len > 0)
            try std.fmt.allocPrint(app.arena, "open (blocked: #{d} is blocked)", .{blocked_by[0]})
        else
            @tagName(issue.state);
        try w.print("#{d: <4} {s: <8} {s}", .{ issue.id, state, issue.title });
        if (issue.issue_type) |kind| try w.print("  [{t}]", .{kind});
        if (names.items.len > 0) try w.print("  {{{s}}}", .{try std.mem.join(app.arena, ", ", names.items)});
        if (issue.parent_id) |parent| try w.print("  (under #{d})", .{parent});
        if (issue.state != .closed) try writeWaiting(app, w, issue.id);
        try w.writeAll("\n");
    }
}

/// Whether `names` has every name of `wanted`, in any case.
fn hasAll(names: []const []const u8, wanted: []const []const u8) bool {
    for (wanted) |name| {
        const clean = std.mem.trim(u8, name, " \t");
        for (names) |other| {
            if (std.ascii.eqlIgnoreCase(other, clean)) break;
        } else return false;
    }
    return true;
}

fn writeWaiting(app: *App, w: *Writer, id: u32) !void {
    var is_first = true;
    for (try issues.listDependencies(&app.db, app.arena, id)) |other| {
        if (other.state == .closed) continue;
        try w.print("{s}#{d}", .{ if (is_first) "  (waits for " else ", ", other.id });
        is_first = false;
    }
    if (!is_first) try w.writeAll(")");
}

const testing = std.testing;

test parseDraft {
    const draft = parseDraft("\n# Add login\r\n\nForm and\nvalidation\n\n").?;
    try testing.expectEqualStrings("Add login", draft.title);
    try testing.expectEqualStrings("Form and\nvalidation", draft.body);
    try testing.expect(draft.depends == null and draft.slug == null);
    const meta = parseDraft("# メール\n\ntype: bug\ndepends: 3, 5\nparent: #2\nslug: email-limit\n\nBody\ndepends: not meta\n").?;
    try testing.expectEqualStrings("bug", meta.type.?);
    try testing.expectEqualStrings("3, 5", meta.depends.?);
    try testing.expectEqualStrings("#2", meta.parent.?);
    try testing.expectEqualStrings("email-limit", meta.slug.?);
    try testing.expectEqualStrings("Body\ndepends: not meta", meta.body);
    for ([_][]const u8{ "Title\nbody", "## Sub\n", "#  \n", "" }) |text| try testing.expect(parseDraft(text) == null);
}
