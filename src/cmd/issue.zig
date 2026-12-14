const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const date = @import("../lib/date.zig");
const Exclude = @import("../lib/exclude.zig").Exclude;
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const history = @import("../lib/history.zig");
const ids = @import("../lib/ids.zig");
const issues = @import("../lib/issues.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");
const update_cmd = @import("update.zig");
const web = @import("web.zig");
const view = @import("review_view.zig");

const lh = paths.localhub_dir;
const lock_path = lh ++ "/tmp/issue.lock";
const worktrees_dir = paths.worktrees_dir;

pub const usage =
    \\Usage: lh issue <subcommand> [args]
            \\
            \\Plan:
            \\  create <title> [--body <text>] [--depends <ids>] [--slug <slug>]
            \\                       Create an issue. No branch is made. --depends 3,5:
            \\                       it waits for #003 and #005. --slug: the branch name
            \\                       part (default: made from the title)
            \\  create --file <path> [--depends <ids>] [--slug <slug>]
            \\                       Create an issue from a Markdown file (see below)
            \\  import [--dry-run] <file>...
            \\                       Create one issue per Markdown file. --dry-run lists
            \\                       the ids, titles, dependencies and branches instead
            \\  edit <id> [--title <t>] [--body <text>] [--slug <slug>]
            \\                       Change an issue. --slug only before it is started
            \\  depends <id> <ids>   Replace its dependencies ("" for none)
            \\  delete <id>          Delete an issue no other issue depends on. Its id is
            \\                       not reused and its branch is kept
            \\
            \\Work:
            \\  start <id> [--from <branch>] [--worktree]
            \\                       Create the issue's branch from base_branch (or
            \\                       <branch>) and switch to it, or switch to it if it
            \\                       exists. Stops if tracked files have uncommitted
            \\                       changes or a dependency is open. --worktree: put the
            \\                       branch in a worktree under .lh-worktrees/ instead
            \\                       and print its path
            \\  link <id> <branch> [--base <branch>]
            \\                       Make an existing branch the issue's branch
            \\  comment <id> <msg>   Add a comment
            \\  uncomment <id> <n>   Delete comment n (numbered in `lh issue show`)
            \\  block <id> <reason>  Set an issue aside
            \\  unblock <id>         Make a blocked issue open again
            \\  close <id>           Close an open or blocked issue
            \\
            \\Look:
            \\  list [--all|--blocked]   Open issues ("waits for #N" while a dependency
            \\                           is open); --all adds blocked and closed ones
            \\  show <id> [--full]       The issue with its reviews. The edited-file lists
            \\                           lh records are summed up; --full: the file as is
            \\  list --web, show <id> --web
            \\                           Open the page in the running `lh serve`
            \\                           (--no-open: print its URL)
            \\
            \\Markdown files: the first line "# Title" is the title. Lines right after
            \\it may set "depends: 3,5" and "slug: email-limit"; the rest is the body.
            \\
            \\References in issues, comments and review findings become links in
            \\`lh serve`: issue#3, review#2, and files as
            \\review#2@main:src/a.zig:10-20. Left-out parts come from where they are
            \\written: @src/a.zig:10 is on the branch of this issue or review.
            \\
;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);

    const sub = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, sub, "create")) {
        try create(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "import")) {
        try import(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "edit")) {
        try edit(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "depends")) {
        try setDepends(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "delete")) {
        try delete(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "start")) {
        try start(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "link")) {
        try link(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try list(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "show")) {
        try show(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "close")) {
        if (rest.len == 0) cli.fail(io, "usage: lh issue close <id>", .{});
        // A blocked issue can be closed too.
        const blocked = issues.findIn(allocator, io, issues.blocked_dir, rest[0]) catch
            cli.fail(io, "invalid issue id: {s}", .{rest[0]});
        const from = if (blocked) |p| blk: {
            allocator.free(p);
            break :blk issues.blocked_dir;
        } else issues.open_dir;
        try move(allocator, io, rest[0], from, issues.closed_dir, .closed, "");
    } else if (std.mem.eql(u8, sub, "comment")) {
        try comment(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "uncomment")) {
        try uncomment(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "block")) {
        if (rest.len < 2) cli.fail(io, "usage: lh issue block <id> <reason>", .{});
        try move(allocator, io, rest[0], issues.open_dir, issues.blocked_dir, .blocked, rest[1]);
    } else if (std.mem.eql(u8, sub, "unblock")) {
        if (rest.len == 0) cli.fail(io, "usage: lh issue unblock <id>", .{});
        try move(allocator, io, rest[0], issues.blocked_dir, issues.open_dir, .unblocked, "");
    } else {
        cli.fail(io, "unknown issue subcommand: {s} (run `lh issue --help`)", .{sub});
    }
}

const config_path = lh ++ "/config";
const default_body = "(describe the issue here)";

/// An issue to create, as given on the command line or in a file.
const Draft = struct {
    title: []const u8,
    body: []const u8,
    /// Dependencies as written, such as "3,5". Null if not given.
    depends: ?[]const u8 = null,
    /// Branch name part. Null: made from the title.
    slug: ?[]const u8 = null,
};

/// Ids that may be depended on without existing yet: the issues created
/// earlier in the same import, [first, before).
const Batch = struct {
    first: u32 = 0,
    before: u32 = 0,
};

// ── create / import ────────────────────────────────────────────────

fn create(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const create_usage = "usage: lh issue create <title> [--body <text>] [--depends <ids>] [--slug <slug>] | --file <path> [--depends <ids>] [--slug <slug>]";
    var title: ?[]const u8 = null;
    var body: ?[]const u8 = null;
    var file: ?[]const u8 = null;
    var depends_arg: ?[]const u8 = null;
    var slug_arg: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (optionValue(io, args, &i, &.{ "--body", "-m" })) |v| {
            body = v;
        } else if (optionValue(io, args, &i, &.{"--file"})) |v| {
            file = v;
        } else if (optionValue(io, args, &i, &.{"--depends"})) |v| {
            depends_arg = v;
        } else if (optionValue(io, args, &i, &.{"--slug"})) |v| {
            slug_arg = v;
        } else if (a.len > 0 and a[0] == '-') {
            cli.fail(io, "unknown option: {s} ({s})", .{ a, create_usage });
        } else if (title == null) {
            title = a;
        } else {
            cli.fail(io, "unexpected argument: {s} ({s})", .{ a, create_usage });
        }
    }

    var file_content: ?[]u8 = null;
    defer if (file_content) |c| allocator.free(c);
    var draft: Draft = if (file) |path| blk: {
        if (title != null or body != null) cli.fail(io, "--file gives the title and body; do not pass them too", .{});
        const c = try readDraftFile(allocator, io, path);
        file_content = c;
        break :blk parseDraft(c) orelse
            cli.fail(io, "{s}: the first line must be \"# Title\"", .{path});
    } else .{
        .title = title orelse cli.fail(io, "{s}", .{create_usage}),
        .body = body orelse default_body,
    };
    if (depends_arg) |d| {
        if (draft.depends != null) cli.fail(io, "the file sets depends: already; do not pass --depends too", .{});
        draft.depends = d;
    }
    if (slug_arg) |s| {
        if (draft.slug != null) cli.fail(io, "the file sets slug: already; do not pass --slug too", .{});
        draft.slug = s;
    }
    try checkDraft(io, draft, file orelse "");

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    var config_lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer config_lk.release();
    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    const depends = try parseDepends(allocator, io, draft.depends orelse "", .{}, null);
    defer allocator.free(depends);
    try addIssue(allocator, io, &cfg, draft, depends);
}

fn import(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    var dry_run = false;
    var paths_list: std.ArrayList([]const u8) = .empty;
    defer paths_list.deinit(allocator);
    for (args) |a| {
        if (std.mem.eql(u8, a, "--dry-run")) {
            dry_run = true;
        } else if (a.len > 0 and a[0] == '-') {
            cli.fail(io, "unknown option: {s} (usage: lh issue import [--dry-run] <file>...)", .{a});
        } else {
            try paths_list.append(allocator, a);
        }
    }
    if (paths_list.items.len == 0) cli.fail(io, "usage: lh issue import [--dry-run] <file>...", .{});
    const n = paths_list.items.len;

    // Read and check every file before creating anything.
    const contents = try allocator.alloc([]u8, n);
    var read_count: usize = 0;
    defer {
        for (contents[0..read_count]) |c| allocator.free(c);
        allocator.free(contents);
    }
    const drafts = try allocator.alloc(Draft, n);
    defer allocator.free(drafts);
    for (paths_list.items, 0..) |path, k| {
        contents[k] = try readDraftFile(allocator, io, path);
        read_count += 1;
        drafts[k] = parseDraft(contents[k]) orelse
            cli.fail(io, "{s}: the first line must be \"# Title\"; nothing was imported", .{path});
        try checkDraft(io, drafts[k], path);
    }

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    var config_lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer config_lk.release();
    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    // A file may depend on existing issues and on files before it.
    const first = cfg.next_issue_id;
    const depends = try allocator.alloc([]u8, n);
    var dep_count: usize = 0;
    defer {
        for (depends[0..dep_count]) |d| allocator.free(d);
        allocator.free(depends);
    }
    for (drafts, 0..) |d, k| {
        const own: u32 = first + @as(u32, @intCast(k));
        depends[k] = try parseDepends(allocator, io, d.depends orelse "", .{ .first = first, .before = own }, own);
        dep_count += 1;
    }

    if (dry_run) {
        try cli.write(io, "Dry run: nothing is created.\n");
        for (drafts, 0..) |d, k| {
            var id_buf: ids.Buf = undefined;
            const id_str = ids.format(&id_buf, first + @as(u32, @intCast(k)));
            const slug = try slugFor(allocator, d);
            defer allocator.free(slug);
            try cli.print(io, "#{s}  {s}\n      branch: feature/issue-{s}-{s}\n", .{ id_str, std.mem.trim(u8, d.title, " \t"), id_str, slug });
            if (depends[k].len > 0) try cli.print(io, "      depends on: {s}\n", .{depends[k]});
        }
        return;
    }
    for (drafts, 0..) |d, k| try addIssue(allocator, io, &cfg, d, depends[k]);
}

/// The value of an option at args[i.*] named one of `names`, advancing i past
/// it. Null if args[i.*] is another argument.
fn optionValue(io: Io, args: []const [:0]const u8, i: *usize, names: []const []const u8) ?[]const u8 {
    for (names) |name| {
        if (!std.mem.eql(u8, args[i.*], name)) continue;
        if (i.* + 1 >= args.len) cli.fail(io, "{s} needs a value", .{name});
        i.* += 1;
        return args[i.*];
    }
    return null;
}

fn readDraftFile(allocator: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    const full = try paths.fromInvocation(allocator, path);
    defer allocator.free(full);
    return Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(1 << 20)) catch |err|
        cli.fail(io, "cannot read {s}: {s}", .{ path, @errorName(err) });
}

/// Title from the first non-blank line "# Title". Lines right after it may be
/// "depends: ..." and "slug: ..."; the rest is the body. Null if the first
/// line is not a single "# " heading with a title.
fn parseDraft(content: []const u8) ?Draft {
    var lines = LineReader{ .rest = content };
    const first = lines.nextNonBlank() orelse return null;
    if (!std.mem.startsWith(u8, first, "# ")) return null;
    const title = std.mem.trim(u8, first[2..], " \t");
    if (title.len == 0 or hasControlChar(title)) return null;

    var draft: Draft = .{ .title = title, .body = default_body };
    while (true) {
        const before = lines.rest;
        const line = lines.nextNonBlank() orelse break;
        if (metaValue(line, "depends")) |v| {
            draft.depends = v;
        } else if (metaValue(line, "slug")) |v| {
            draft.slug = v;
        } else {
            lines.rest = before;
            break;
        }
    }
    const body = std.mem.trim(u8, lines.rest, " \t\r\n");
    if (body.len > 0) draft.body = body;
    return draft;
}

const LineReader = struct {
    rest: []const u8,

    /// The next line that is not blank, trimmed. Null at the end.
    fn nextNonBlank(self: *LineReader) ?[]const u8 {
        while (self.rest.len > 0) {
            const end = std.mem.findScalar(u8, self.rest, '\n') orelse self.rest.len;
            const line = std.mem.trim(u8, self.rest[0..end], " \t\r");
            self.rest = if (end < self.rest.len) self.rest[end + 1 ..] else self.rest[end..];
            if (line.len > 0) return line;
        }
        return null;
    }
};

/// "depends: 3,5" -> "3,5" for key "depends".
fn metaValue(line: []const u8, key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, key) or line.len <= key.len or line[key.len] != ':') return null;
    return std.mem.trim(u8, line[key.len + 1 ..], " \t");
}

test parseDraft {
    const d = parseDraft("\n# Add login\r\n\nForm and\nvalidation\n\n") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Add login", d.title);
    try std.testing.expectEqualStrings("Form and\nvalidation", d.body);
    try std.testing.expect(d.depends == null and d.slug == null);
    const only = parseDraft("# Title only\n") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings(default_body, only.body);
    const meta = parseDraft("# メール\n\ndepends: 3, 5\nslug: email-limit\n\nBody\ndepends: not meta\n") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("3, 5", meta.depends orelse "");
    try std.testing.expectEqualStrings("email-limit", meta.slug orelse "");
    try std.testing.expectEqualStrings("Body\ndepends: not meta", meta.body);
    try std.testing.expect(parseDraft("Title\nbody") == null);
    try std.testing.expect(parseDraft("## Sub\n") == null);
    try std.testing.expect(parseDraft("#  \n") == null);
    try std.testing.expect(parseDraft("") == null);
}

/// Fail on a title or slug that cannot be used. `source` names the file, if any.
fn checkDraft(io: Io, d: Draft, source: []const u8) !void {
    const sep: []const u8 = if (source.len > 0) ": " else "";
    const title = std.mem.trim(u8, d.title, " \t");
    if (title.len == 0 or hasControlChar(title)) cli.fail(io, "{s}{s}the title must be a single non-empty line", .{ source, sep });
    if (d.slug) |s| if (!isValidSlug(s)) cli.fail(io, "{s}{s}invalid slug \"{s}\": use a-z, 0-9 and - (up to 60)", .{ source, sep, s });
}

fn isValidSlug(s: []const u8) bool {
    if (s.len == 0 or s.len > 60 or s[0] == '-' or s[s.len - 1] == '-') return false;
    for (s) |c| {
        if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-')) return false;
    }
    return true;
}

test isValidSlug {
    try std.testing.expect(isValidSlug("email-topic-limit"));
    try std.testing.expect(!isValidSlug("Email"));
    try std.testing.expect(!isValidSlug("-x"));
    try std.testing.expect(!isValidSlug("a/b"));
    try std.testing.expect(!isValidSlug(""));
}

fn slugFor(allocator: std.mem.Allocator, d: Draft) ![]u8 {
    if (d.slug) |s| return allocator.dupe(u8, s);
    return toSlug(allocator, d.title);
}

/// "3,5" -> "003, 005". Each id must name an existing issue or one in `batch`,
/// and not `self_id`. Caller owns the result.
fn parseDepends(allocator: std.mem.Allocator, io: Io, text: []const u8, batch: Batch, self_id: ?u32) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.splitScalar(u8, text, ',');
    while (it.next()) |raw| {
        const part = std.mem.trim(u8, raw, " \t#");
        if (part.len == 0) continue;
        const num = std.fmt.parseInt(u32, part, 10) catch cli.fail(io, "invalid issue id in depends: {s}", .{part});
        if (self_id) |s| if (num == s) cli.fail(io, "an issue cannot depend on itself (#{s})", .{part});
        var buf: ids.Buf = undefined;
        const id = ids.format(&buf, num);
        const in_batch = num >= batch.first and num < batch.before;
        if (!in_batch) {
            const path = try issues.find(allocator, io, id) orelse cli.fail(io, "depends: issue #{s} not found", .{id});
            allocator.free(path);
        }
        if (out.items.len > 0) try out.appendSlice(allocator, ", ");
        try out.appendSlice(allocator, id);
    }
    return out.toOwnedSlice(allocator);
}

/// Write a new open issue with the next id and advance next_issue_id.
/// The caller holds the issue and config locks. `depends` is "003, 005" or "".
fn addIssue(allocator: std.mem.Allocator, io: Io, cfg: *config_mod.Config, draft: Draft, depends: []const u8) !void {
    const title = std.mem.trim(u8, draft.title, " \t");
    const id = cfg.next_issue_id;
    var id_buf: ids.Buf = undefined;
    const id_str = ids.format(&id_buf, id);

    if (try issues.find(allocator, io, id_str)) |existing| {
        defer allocator.free(existing);
        cli.fail(io, "{s} already uses #{s}; set a free id with `lh config set next_issue_id <n>`", .{ existing, id_str });
    }

    const slug = try slugFor(allocator, draft);
    defer allocator.free(slug);
    const filename = try std.fmt.allocPrint(allocator, "{s}/{s}-{s}.md", .{ issues.open_dir, id_str, slug });
    defer allocator.free(filename);

    // branch and base are filled in by `lh issue start` or `lh issue link`.
    const issue_content = try std.fmt.allocPrint(allocator,
        \\---
        \\id: {s}
        \\title: {s}
        \\status: open
        \\created: {s}
        \\depends: {s}
        \\branch:
        \\base:
        \\---
        \\
        \\# {s}
        \\
        \\## Description
        \\
        \\{s}
        \\
    , .{ id_str, title, &date.today(allocator, io), depends, title, draft.body });
    defer allocator.free(issue_content);

    try Io.Dir.cwd().createDirPath(io, issues.open_dir);
    try Io.Dir.cwd().writeFile(io, .{
        .sub_path = filename,
        .data = issue_content,
        .flags = .{ .exclusive = true },
    });

    cfg.next_issue_id = id + 1;
    try config_mod.write(io, config_path, cfg.*);
    try history.record(allocator, io, id_str, .created, "");

    try cli.print(io, "Created issue #{s}: {s}\nFile: {s}\n", .{ id_str, title, filename });
    if (depends.len > 0) try cli.print(io, "Depends on: {s}\n", .{depends});
}

// ── edit / depends / delete ────────────────────────────────────────

fn edit(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const edit_usage = "usage: lh issue edit <id> [--title <title>] [--body <text>] [--slug <slug>]";
    if (args.len < 2 or args[0].len == 0 or args[0][0] == '-') cli.fail(io, "{s}", .{edit_usage});
    var new_title: ?[]const u8 = null;
    var new_body: ?[]const u8 = null;
    var new_slug: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (optionValue(io, args, &i, &.{"--title"})) |v| {
            new_title = std.mem.trim(u8, v, " \t");
        } else if (optionValue(io, args, &i, &.{ "--body", "-m" })) |v| {
            new_body = v;
        } else if (optionValue(io, args, &i, &.{"--slug"})) |v| {
            new_slug = v;
        } else {
            cli.fail(io, "unexpected argument: {s} ({s})", .{ args[i], edit_usage });
        }
    }
    if (new_title) |t| if (t.len == 0 or hasControlChar(t)) cli.fail(io, "the title must be a single non-empty line", .{});
    if (new_slug) |s| if (!isValidSlug(s)) cli.fail(io, "invalid slug \"{s}\": use a-z, 0-9 and - (up to 60)", .{s});

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const path = try findIssue(allocator, io, args[0]);
    defer allocator.free(path);
    var content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);

    if (new_title) |t| {
        const old = issues.frontmatterField(content, "title") orelse "";
        const old_heading = try std.fmt.allocPrint(allocator, "\n# {s}\n", .{old});
        defer allocator.free(old_heading);
        const new_heading = try std.fmt.allocPrint(allocator, "\n# {s}\n", .{t});
        defer allocator.free(new_heading);
        const titled = try issues.putFrontmatterField(allocator, content, "title", t) orelse
            cli.fail(io, "{s} has no frontmatter", .{path});
        allocator.free(content);
        content = titled;
        if (std.mem.find(u8, content, old_heading)) |at| {
            const replaced = try std.mem.concat(allocator, u8, &.{ content[0..at], new_heading, content[at + old_heading.len ..] });
            allocator.free(content);
            content = replaced;
        }
    }
    if (new_body) |b| {
        const replaced = try replaceDescription(allocator, content, b) orelse
            cli.fail(io, "{s} has no \"## Description\" section", .{path});
        allocator.free(content);
        content = replaced;
    }
    try files.writeAtomic(io, path, content);

    if (new_slug) |s| {
        const branch = issues.frontmatterField(content, "branch") orelse "";
        if (branch.len > 0) cli.fail(io, "issue #{s} already has the branch {s}; the slug can only change before it is started", .{ args[0], branch });
        const name = std.fs.path.basename(path);
        const id_part = name[0 .. std.mem.findScalar(u8, name, '-') orelse name.len];
        const dir = std.fs.path.dirname(path) orelse ".";
        const new_path = try std.fmt.allocPrint(allocator, "{s}/{s}-{s}.md", .{ dir, id_part, s });
        defer allocator.free(new_path);
        if (!std.mem.eql(u8, new_path, path)) {
            if (files.exists(io, new_path)) cli.fail(io, "{s} already exists", .{new_path});
            try Io.Dir.rename(.cwd(), path, .cwd(), new_path, io);
        }
    }
    try cli.print(io, "Updated issue #{s}\n", .{args[0]});
}

/// Copy of `content` with the text under "## Description" (up to the first
/// "### " comment) replaced by `body`. Null if there is no such section.
fn replaceDescription(allocator: std.mem.Allocator, content: []const u8, body: []const u8) !?[]u8 {
    const marker = "\n## Description\n\n";
    const at = std.mem.find(u8, content, marker) orelse return null;
    const body_start = at + marker.len;
    // Comments are appended as "\n### <date>\n\n...", after a blank line.
    const body_end = if (std.mem.findPos(u8, content, body_start, "\n\n### ")) |p| p + 1 else content.len;
    return try std.mem.concat(allocator, u8, &.{ content[0..body_start], std.mem.trim(u8, body, " \t\r\n"), "\n", content[body_end..] });
}

test replaceDescription {
    const a = std.testing.allocator;
    const doc = "---\nid: 001\n---\n\n# T\n\n## Description\n\nold\ntext\n\n### 2026-01-01\n\nnote\n";
    const out = try replaceDescription(a, doc, "new") orelse return error.TestUnexpectedResult;
    defer a.free(out);
    try std.testing.expectEqualStrings("---\nid: 001\n---\n\n# T\n\n## Description\n\nnew\n\n### 2026-01-01\n\nnote\n", out);
    const plain = try replaceDescription(a, "x\n## Description\n\nold\n", "new\n") orelse return error.TestUnexpectedResult;
    defer a.free(plain);
    try std.testing.expectEqualStrings("x\n## Description\n\nnew\n", plain);
    try std.testing.expect(try replaceDescription(a, "no section\n", "x") == null);
}

fn setDepends(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len != 2) cli.fail(io, "usage: lh issue depends <id> <ids>   (\"\" for none)", .{});

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const path = try findIssue(allocator, io, args[0]);
    defer allocator.free(path);
    const self_id = std.fmt.parseInt(u32, args[0], 10) catch cli.fail(io, "invalid issue id: {s}", .{args[0]});
    const depends = try parseDepends(allocator, io, args[1], .{}, self_id);
    defer allocator.free(depends);

    // Refuse a cycle: none of the new dependencies may depend on this issue.
    var it = std.mem.splitSequence(u8, depends, ", ");
    while (it.next()) |dep| {
        if (dep.len == 0) continue;
        var visited: std.StringHashMapUnmanaged(void) = .empty;
        defer {
            var keys = visited.keyIterator();
            while (keys.next()) |k| allocator.free(k.*);
            visited.deinit(allocator);
        }
        if (try reaches(allocator, io, dep, self_id, &visited)) {
            cli.fail(io, "#{s} already depends on #{s}, directly or through other issues", .{ dep, args[0] });
        }
    }

    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);
    const updated = try issues.putFrontmatterField(allocator, content, "depends", depends) orelse
        cli.fail(io, "{s} has no frontmatter", .{path});
    defer allocator.free(updated);
    try files.writeAtomic(io, path, updated);

    if (depends.len == 0) {
        try cli.print(io, "Issue #{s} depends on nothing\n", .{args[0]});
    } else {
        try cli.print(io, "Issue #{s} depends on {s}\n", .{ args[0], depends });
    }
}

/// Whether issue `from` depends on issue `target`, directly or through others.
fn reaches(allocator: std.mem.Allocator, io: Io, from: []const u8, target: u32, visited: *std.StringHashMapUnmanaged(void)) !bool {
    const from_num = std.fmt.parseInt(u32, from, 10) catch return false;
    if (from_num == target) return true;
    if (visited.contains(from)) return false;
    try visited.put(allocator, try allocator.dupe(u8, from), {});

    const path = try issues.find(allocator, io, from) orelse return false;
    defer allocator.free(path);
    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);
    var it = std.mem.splitScalar(u8, issues.frontmatterField(content, "depends") orelse "", ',');
    while (it.next()) |raw| {
        const dep = std.mem.trim(u8, raw, " \t");
        if (dep.len > 0 and try reaches(allocator, io, dep, target, visited)) return true;
    }
    return false;
}

fn delete(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len != 1) cli.fail(io, "usage: lh issue delete <id>", .{});

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const path = try findIssue(allocator, io, args[0]);
    defer allocator.free(path);
    var id_buf: ids.Buf = undefined;
    const id = ids.normalize(&id_buf, args[0]) catch unreachable; // findIssue checked it

    const dependents = try dependentsOf(allocator, io, id);
    defer allocator.free(dependents);
    if (dependents.len > 0) {
        cli.fail(io, "{s} depend on #{s}; change that first with `lh issue depends`", .{ dependents, id });
    }

    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);
    const branch = issues.frontmatterField(content, "branch") orelse "";

    try Io.Dir.cwd().deleteFile(io, path);
    try history.remove(allocator, io, id);
    try cli.print(io, "Deleted issue #{s} ({s})\n", .{ id, path });
    if (branch.len > 0) try cli.print(io, "Its branch {s} is kept.\n", .{branch});
}

/// "#004, #007" for the issues whose depends list `id`, or "". Caller owns the result.
fn dependentsOf(allocator: std.mem.Allocator, io: Io, id: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for ([_][]const u8{ issues.open_dir, issues.blocked_dir, issues.closed_dir }) |dir_path| {
        var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer dir.close(io);
        var iter = dir.iterate();
        while (try iter.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
            const content = try dir.readFileAlloc(io, entry.name, allocator, .limited(16 << 20));
            defer allocator.free(content);
            var it = std.mem.splitScalar(u8, issues.frontmatterField(content, "depends") orelse "", ',');
            while (it.next()) |raw| {
                if (!std.mem.eql(u8, std.mem.trim(u8, raw, " \t"), id)) continue;
                if (out.items.len > 0) try out.appendSlice(allocator, ", ");
                try out.print(allocator, "#{s}", .{entry.name[0 .. std.mem.findScalar(u8, entry.name, '-') orelse entry.name.len]});
                break;
            }
        }
    }
    return out.toOwnedSlice(allocator);
}

/// "#003, #005" for the dependencies of an issue that are not closed, or "".
/// Caller owns the result.
pub fn waitingFor(allocator: std.mem.Allocator, io: Io, content: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.splitScalar(u8, issues.frontmatterField(content, "depends") orelse "", ',');
    while (it.next()) |raw| {
        const id = std.mem.trim(u8, raw, " \t");
        if (id.len == 0) continue;
        const closed = issues.findIn(allocator, io, issues.closed_dir, id) catch null;
        if (closed) |p| {
            allocator.free(p);
            continue;
        }
        if (out.items.len > 0) try out.appendSlice(allocator, ", ");
        try out.print(allocator, "#{s}", .{id});
    }
    return out.toOwnedSlice(allocator);
}

// ── start / link ───────────────────────────────────────────────────

fn start(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const start_usage = "usage: lh issue start <id> [--from <branch>] [--worktree]";
    if (args.len == 0 or args[0].len == 0 or args[0][0] == '-') cli.fail(io, "{s}", .{start_usage});
    var from: ?[]const u8 = null;
    var worktree = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (optionValue(io, args, &i, &.{"--from"})) |v| {
            from = v;
        } else if (std.mem.eql(u8, args[i], "--worktree")) {
            worktree = true;
        } else {
            cli.fail(io, "unexpected argument: {s} ({s})", .{ args[i], start_usage });
        }
    }

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const path = issues.findIn(allocator, io, issues.open_dir, args[0]) catch
        cli.fail(io, "invalid issue id: {s}", .{args[0]}) orelse
        cli.fail(io, "issue #{s} is not open (see `lh issue list --all`)", .{args[0]});
    defer allocator.free(path);
    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);

    const waiting = try waitingFor(allocator, io, content);
    defer allocator.free(waiting);
    if (waiting.len > 0) cli.fail(io, "issue #{s} waits for {s}; close those first", .{ args[0], waiting });

    // The branch recorded by start or link; otherwise 001-add-login.md -> feature/issue-001-add-login.
    const recorded = issues.frontmatterField(content, "branch") orelse "";
    const name = std.fs.path.basename(path);
    const branch = if (recorded.len > 0)
        try allocator.dupe(u8, recorded)
    else
        try std.fmt.allocPrint(allocator, "feature/issue-{s}", .{name[0 .. name.len - 3]});
    defer allocator.free(branch);

    const exists = try git.branchExists(allocator, io, branch);
    if (exists and from != null) cli.fail(io, "{s} already exists; --from only applies when it is created", .{branch});

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);
    const recorded_base = issues.frontmatterField(content, "base") orelse "";
    const base = if (exists and recorded_base.len > 0) recorded_base else from orelse
        try issues.defaultBase(allocator, io, cfg.base_branch) orelse
        cli.fail(io, "no base branch: run `lh config set base_branch <branch>` or pass --from <branch>", .{});
    if (!exists and (!try git.isValidBranchName(allocator, io, base) or !try git.branchExists(allocator, io, base))) {
        cli.fail(io, "base branch {s} does not exist or has no commits", .{base});
    }

    if (worktree) {
        try startInWorktree(allocator, io, branch, base, exists);
    } else {
        if (try git.hasTrackedChanges(allocator, io)) {
            cli.fail(io, "commit or stash your changes first: lh issue start switches to {s} (or use --worktree)", .{branch});
        }
        if (exists) {
            try gitOrFail(allocator, io, &.{ "switch", branch });
            try cli.print(io, "Switched to {s}\n", .{branch});
        } else {
            try gitOrFail(allocator, io, &.{ "switch", "-c", branch, base });
            try cli.print(io, "Created branch {s} from {s} and switched to it\n", .{ branch, base });
        }
    }

    // Record the branch and where it came from; lh review start diffs against it.
    try recordBranch(allocator, io, path, content, branch, base);
    if (recorded.len == 0) try history.record(allocator, io, idOf(path), .started, branch);
}

/// ".localhub/issues/open/003-x.md" -> "003".
fn idOf(path: []const u8) []const u8 {
    const name = std.fs.path.basename(path);
    return name[0 .. std.mem.findScalar(u8, name, '-') orelse name.len];
}

/// Put `branch` in a worktree under .lh-worktrees/ (or find the one it is in)
/// and print its path. The current checkout is not touched.
fn startInWorktree(allocator: std.mem.Allocator, io: Io, branch: []const u8, base: []const u8, exists: bool) !void {
    if (try worktreeOf(allocator, io, branch)) |existing| {
        defer allocator.free(existing);
        try cli.print(io, "{s} is checked out in {s}\ncd {s}\n", .{ branch, existing, existing });
        return;
    }

    // feature/issue-001-add-login -> .lh-worktrees/issue-001-add-login
    const short = if (std.mem.startsWith(u8, branch, "feature/")) branch["feature/".len..] else branch;
    const dir_name = try allocator.dupe(u8, short);
    defer allocator.free(dir_name);
    std.mem.replaceScalar(u8, dir_name, '/', '-');
    const root = try std.process.currentPathAlloc(io, allocator);
    defer allocator.free(root);
    const wt_path = try std.fs.path.join(allocator, &.{ root, worktrees_dir, dir_name });
    defer allocator.free(wt_path);
    if (files.exists(io, wt_path)) cli.fail(io, "{s} already exists but is not a worktree of {s}", .{ wt_path, branch });

    // Keep the worktrees out of `git status` and commits.
    const exclude = try Exclude.read(allocator, io);
    defer exclude.deinit(allocator);
    try exclude.addMissing(allocator, io, &.{update_cmd.worktrees_pattern});

    if (exists) {
        try gitOrFail(allocator, io, &.{ "worktree", "add", wt_path, branch });
        try cli.print(io, "Checked out {s} in {s}\ncd {s}\n", .{ branch, wt_path, wt_path });
    } else {
        try gitOrFail(allocator, io, &.{ "worktree", "add", "-b", branch, wt_path, base });
        try cli.print(io, "Created branch {s} from {s} in {s}\ncd {s}\n", .{ branch, base, wt_path, wt_path });
    }
}

/// Path of the worktree that has `branch` checked out, or null. Caller owns the result.
fn worktreeOf(allocator: std.mem.Allocator, io: Io, branch: []const u8) !?[]u8 {
    const out = git.runOrFail(allocator, io, &.{ "worktree", "list", "--porcelain" }) catch return null;
    defer allocator.free(out);
    const ref = try std.fmt.allocPrint(allocator, "branch refs/heads/{s}", .{branch});
    defer allocator.free(ref);
    var current: []const u8 = "";
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "worktree ")) current = line["worktree ".len..];
        if (std.mem.eql(u8, line, ref)) return try allocator.dupe(u8, current);
    }
    return null;
}

fn link(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const link_usage = "usage: lh issue link <id> <branch> [--base <branch>]";
    if (args.len < 2) cli.fail(io, "{s}", .{link_usage});
    var base_arg: ?[]const u8 = null;
    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        if (optionValue(io, args, &i, &.{"--base"})) |v| {
            base_arg = v;
        } else {
            cli.fail(io, "unexpected argument: {s} ({s})", .{ args[i], link_usage });
        }
    }
    const branch = args[1];
    if (!try git.isValidBranchName(allocator, io, branch) or !try git.branchExists(allocator, io, branch)) {
        cli.fail(io, "branch {s} does not exist", .{branch});
    }

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    const path = try findIssue(allocator, io, args[0]);
    defer allocator.free(path);
    if (try issues.findByBranch(allocator, io, branch)) |other| {
        defer allocator.free(other);
        if (!std.mem.eql(u8, other, path)) cli.fail(io, "{s} is already the branch of {s}", .{ branch, other });
    }

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);
    const base = base_arg orelse try issues.defaultBase(allocator, io, cfg.base_branch) orelse
        cli.fail(io, "no base branch: pass --base <branch>", .{});
    if (!try git.isValidBranchName(allocator, io, base) or !try git.branchExists(allocator, io, base)) {
        cli.fail(io, "base branch {s} does not exist", .{base});
    }

    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);
    try recordBranch(allocator, io, path, content, branch, base);
    try history.record(allocator, io, idOf(path), .linked, branch);
    try cli.print(io, "Issue #{s} now uses the branch {s} (base {s})\n", .{ args[0], branch, base });
}

/// Write "branch:" and "base:" into the issue's frontmatter.
fn recordBranch(allocator: std.mem.Allocator, io: Io, path: []const u8, content: []const u8, branch: []const u8, base: []const u8) !void {
    const with_branch = try issues.putFrontmatterField(allocator, content, "branch", branch) orelse return;
    defer allocator.free(with_branch);
    const with_base = try issues.putFrontmatterField(allocator, with_branch, "base", base) orelse return;
    defer allocator.free(with_base);
    if (!std.mem.eql(u8, with_base, content)) try files.writeAtomic(io, path, with_base);
}

fn gitOrFail(allocator: std.mem.Allocator, io: Io, args: []const []const u8) !void {
    var r = try git.run(allocator, io, args);
    defer r.deinit(allocator);
    if (!r.success()) cli.fail(io, "git {s} failed: {s}", .{ args[0], std.mem.trim(u8, r.stderr, " \r\n") });
}

// ── list / show / move / comment ───────────────────────────────────

fn list(allocator: std.mem.Allocator, io: Io, all_args: []const [:0]const u8) !void {
    const parsed = try web.takeOptions(allocator, io, all_args);
    defer allocator.free(parsed.rest);
    const args = parsed.rest;
    var show_all = false;
    var show_blocked = false;
    for (args) |a| {
        if (std.mem.eql(u8, a, "--all")) {
            show_all = true;
        } else if (std.mem.eql(u8, a, "--blocked")) {
            show_blocked = true;
        } else {
            cli.fail(io, "unknown argument: {s}", .{a});
        }
    }
    // The page lists every issue, grouped by status.
    if (parsed.options.web) return web.open(allocator, io, .issues, parsed.options.no_open);

    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;

    if (show_blocked) {
        try listDir(allocator, io, w, issues.blocked_dir, "blocked");
    } else if (show_all) {
        try listDir(allocator, io, w, issues.open_dir, "open");
        try listDir(allocator, io, w, issues.blocked_dir, "blocked");
        try listDir(allocator, io, w, issues.closed_dir, "closed");
    } else {
        try listDir(allocator, io, w, issues.open_dir, "open");
    }

    try w.flush();
}

/// One "#001  open    Title" line per issue in dir_path, sorted by id, with
/// "  (waits for #003)" for open or blocked issues whose dependencies are not closed.
pub fn listDir(allocator: std.mem.Allocator, io: Io, w: *Io.Writer, dir_path: []const u8, status: []const u8) !void {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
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
    std.mem.sort([]const u8, names.items, {}, lessThanById);

    for (names.items) |file_name| {
        // 001-slug.md -> id "001", fallback title "slug"
        const name = file_name[0 .. file_name.len - 3];
        const dash_pos = std.mem.findScalar(u8, name, '-') orelse continue;
        const id_part = name[0..dash_pos];

        const content = try dir.readFileAlloc(io, file_name, allocator, .limited(1 << 20));
        defer allocator.free(content);
        const title = issues.frontmatterField(content, "title") orelse name[dash_pos + 1 ..];

        try w.print("#{s}  {s: <8}{s}", .{ id_part, status, title });
        if (!std.mem.eql(u8, dir_path, issues.closed_dir)) {
            const waiting = try waitingFor(allocator, io, content);
            defer allocator.free(waiting);
            if (waiting.len > 0) try w.print("  (waits for {s})", .{waiting});
        }
        try w.writeAll("\n");
    }
}

fn lessThanById(_: void, a: []const u8, b: []const u8) bool {
    const ida = std.fmt.parseInt(u32, a[0 .. std.mem.findScalar(u8, a, '-') orelse a.len], 10) catch 0;
    const idb = std.fmt.parseInt(u32, b[0 .. std.mem.findScalar(u8, b, '-') orelse b.len], 10) catch 0;
    return ida < idb;
}

fn show(allocator: std.mem.Allocator, io: Io, all_args: []const [:0]const u8) !void {
    const parsed = try web.takeOptions(allocator, io, all_args);
    defer allocator.free(parsed.rest);
    var full = false;
    var id_arg: ?[]const u8 = null;
    for (parsed.rest) |a| {
        if (std.mem.eql(u8, a, "--full")) {
            full = true;
        } else if (id_arg == null and a.len > 0 and a[0] != '-') {
            id_arg = a;
        } else {
            cli.fail(io, "unexpected argument: {s} (usage: lh issue show <id> [--full] [--web])", .{a});
        }
    }
    const id_text = id_arg orelse cli.fail(io, "usage: lh issue show <id> [--full] [--web]", .{});

    const path = try findIssue(allocator, io, id_text);
    defer allocator.free(path);
    const name = std.fs.path.basename(path);
    const id = name[0 .. std.mem.findScalar(u8, name, '-') orelse name.len];
    if (parsed.options.web) return web.open(allocator, io, .{ .issue = id }, parsed.options.no_open);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const content = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20));
    if (full) return cli.write(io, content);

    // The edited-file lists lh flush appends are summed up in one line.
    const auto = try issues.splitAuto(arena, content);
    const split = try history.splitComments(arena, content);
    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;
    try w.writeAll(std.mem.trimEnd(u8, split.head, "\r\n"));
    try w.writeAll("\n");
    if (auto.files.len > 0) {
        try w.print("\n(Files edited by Claude Code: {d}, recorded automatically; --full shows them)\n", .{auto.files.len});
    } else if (auto.sections > 0) {
        try w.print("\n(Edit records by Claude Code: {d}; --full shows them)\n", .{auto.sections});
    }

    const reviews = try view.reviewsOf(arena, io, id);
    const refs = try arena.alloc(history.ReviewRef, reviews.len);
    for (reviews, refs) |r, *ref| ref.* = .{ .id = r.id, .created = r.created };
    const items = try history.timeline(arena, try history.read(arena, io, id), split.comments, issues.frontmatterField(content, "created"), refs);
    if (items.len > 0) {
        try w.writeAll("\nActivity:\n");
        for (items) |item| switch (item) {
            .event => |e| {
                try w.print("  {s}  ", .{&history.displayTime(e.at)});
                try history.writeEvent(w, e, false);
                try w.writeAll("\n");
            },
            .comment => |c| {
                try w.print("  {s}  comment {d}:\n", .{ &history.displayTime(c.c.at), c.n });
                var lines = std.mem.splitScalar(u8, c.c.text, '\n');
                while (lines.next()) |line| try w.print("      {s}\n", .{line});
            },
        };
    }
    if (reviews.len > 0) {
        try w.writeAll("\nReviews:\n");
        for (reviews) |r| {
            try w.print("  #{s}  {s: <7}{s}\n", .{ r.id, if (r.done) "done" else "active", r.verdict orelse "" });
        }
        try w.writeAll("  (lh review show <id>)\n");
    }
    try w.flush();
}

/// Path of the issue `id_text` in open/, blocked/ or closed/; fails if there is none.
fn findIssue(allocator: std.mem.Allocator, io: Io, id_text: []const u8) ![]u8 {
    return issues.find(allocator, io, id_text) catch |err| switch (err) {
        error.InvalidId => cli.fail(io, "invalid issue id: {s}", .{id_text}),
        else => return err,
    } orelse cli.fail(io, "issue #{s} not found", .{id_text});
}

/// Move an issue between open/, blocked/ and closed/, set its status to the
/// destination directory name, and record `event` in its timeline.
fn move(allocator: std.mem.Allocator, io: Io, id_text: []const u8, from: []const u8, to: []const u8, event: history.Kind, detail: []const u8) !void {
    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    try Io.Dir.cwd().createDirPath(io, to);

    const src_path = try issues.findIn(allocator, io, from, id_text) orelse
        cli.fail(io, "issue #{s} not found in {s}/", .{ id_text, from });
    defer allocator.free(src_path);

    const dest_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ to, std.fs.path.basename(src_path) });
    defer allocator.free(dest_path);

    if (files.exists(io, dest_path)) cli.fail(io, "{s} already exists", .{dest_path});
    try Io.Dir.rename(.cwd(), src_path, .cwd(), dest_path, io);

    const content = try Io.Dir.cwd().readFileAlloc(io, dest_path, allocator, .limited(16 << 20));
    defer allocator.free(content);
    if (try issues.setFrontmatterField(allocator, content, "status", std.fs.path.basename(to))) |updated| {
        defer allocator.free(updated);
        try files.writeAtomic(io, dest_path, updated);
    }

    try history.record(allocator, io, idOf(dest_path), event, detail);

    try cli.print(io, "Moved issue #{s} to {s}\n", .{ id_text, dest_path });
}

fn comment(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len != 2) cli.fail(io, "usage: lh issue comment <id> <message>", .{});
    const text = std.mem.trim(u8, args[1], " \t\r\n");
    if (text.len == 0) cli.fail(io, "the comment is empty", .{});

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    const path = try findIssue(allocator, io, args[0]);
    defer allocator.free(path);

    // "### 2026-12-15 10:32:05": the timeline orders comments by it.
    const stamp = date.timestamp(allocator, io);
    const entry = try std.fmt.allocPrint(allocator, "\n### {s} {s}\n\n{s}\n", .{ stamp[0..10], stamp[11..], text });
    defer allocator.free(entry);
    try files.append(io, path, entry);
    try cli.print(io, "Added comment to issue #{s}\n", .{args[0]});
}

fn uncomment(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const uncomment_usage = "usage: lh issue uncomment <id> <n> (n: the comment's number in `lh issue show`)";
    if (args.len != 2) cli.fail(io, "{s}", .{uncomment_usage});
    const n = std.fmt.parseInt(usize, args[1], 10) catch cli.fail(io, "{s}", .{uncomment_usage});

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    const path = try findIssue(allocator, io, args[0]);
    defer allocator.free(path);

    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const content = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20));
    const split = try history.splitComments(arena, content);
    if (n == 0 or n > split.comments.len) {
        cli.fail(io, "issue #{s} has no comment {d} (it has {d})", .{ args[0], n, split.comments.len });
    }
    const c = split.comments[n - 1];
    try files.writeAtomic(io, path, try std.mem.concat(arena, u8, &.{ content[0..c.start], content[c.end..] }));
    try cli.print(io, "Deleted comment {d} ({s}) of issue #{s}\n", .{ n, c.at, args[0] });
}

// ── helpers ────────────────────────────────────────────────────────

fn hasControlChar(text: []const u8) bool {
    for (text) |c| {
        if (std.ascii.isControl(c)) return true;
    }
    return false;
}

fn toSlug(allocator: std.mem.Allocator, title: []const u8) ![]u8 {
    var slug: std.ArrayList(u8) = .empty;
    errdefer slug.deinit(allocator);

    for (title) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            try slug.append(allocator, std.ascii.toLower(c));
        } else if (slug.items.len > 0 and slug.items[slug.items.len - 1] != '-') {
            try slug.append(allocator, '-');
        }
    }
    if (slug.items.len > 0 and slug.items[slug.items.len - 1] == '-') _ = slug.pop();
    if (slug.items.len == 0) try slug.appendSlice(allocator, "untitled");

    return slug.toOwnedSlice(allocator);
}

test toSlug {
    const a = std.testing.allocator;
    const s1 = try toSlug(a, "Add login page!");
    defer a.free(s1);
    try std.testing.expectEqualStrings("add-login-page", s1);
    const s2 = try toSlug(a, "ログイン");
    defer a.free(s2);
    try std.testing.expectEqualStrings("untitled", s2);
}
