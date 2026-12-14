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
const lock_path = lh ++ "/tmp/issue.lock";

pub const usage =
    \\Usage: lh issue <subcommand> [args]
            \\
            \\Subcommands:
            \\  create <title> [--body <text>] [--depends <ids>]
            \\  create --file <path> [--depends <ids>]
            \\                                 Create an issue. No branch is made and the
            \\                                 current branch stays. With --file, the first
            \\                                 line "# Title" is the title and the rest the
            \\                                 body. --depends 3,5: it waits for #003, #005
            \\  import <file>...               Create one issue per Markdown file, as --file
            \\  start <id> [--from <branch>]   Create the issue's branch from base_branch (or
            \\                                 <branch>) and switch to it, or switch to it if
            \\                                 it exists. Stops if tracked files have
            \\                                 uncommitted changes or a dependency is open
            \\  list [--all|--blocked]         List issues; "waits for #..." marks issues
            \\                                 whose dependencies are not closed
            \\  show <id>                      Show issue details
            \\  close <id>                     Close an open or blocked issue
            \\  comment <id> <msg>             Add a comment
            \\  block <id> <reason>            Block an issue
            \\  unblock <id>                   Unblock an issue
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
    } else if (std.mem.eql(u8, sub, "start")) {
        try start(allocator, io, rest);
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
        try move(allocator, io, rest[0], from, issues.closed_dir, null);
    } else if (std.mem.eql(u8, sub, "comment")) {
        try comment(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "block")) {
        if (rest.len < 2) cli.fail(io, "usage: lh issue block <id> <reason>", .{});
        const note = try std.fmt.allocPrint(allocator, "Blocked: {s}", .{rest[1]});
        defer allocator.free(note);
        try move(allocator, io, rest[0], issues.open_dir, issues.blocked_dir, note);
    } else if (std.mem.eql(u8, sub, "unblock")) {
        if (rest.len == 0) cli.fail(io, "usage: lh issue unblock <id>", .{});
        try move(allocator, io, rest[0], issues.blocked_dir, issues.open_dir, "Unblocked");
    } else {
        cli.fail(io, "unknown issue subcommand: {s} (run `lh issue --help`)", .{sub});
    }
}

const config_path = lh ++ "/config";
const default_body = "(describe the issue here)";

/// Title and body of an issue to create.
const Draft = struct {
    title: []const u8,
    body: []const u8,
};

fn create(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const create_usage = "usage: lh issue create <title> [--body <text>] [--depends <ids>] | --file <path> [--depends <ids>]";
    var title: ?[]const u8 = null;
    var body: ?[]const u8 = null;
    var file: ?[]const u8 = null;
    var depends_arg: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const is_body = std.mem.eql(u8, a, "--body") or std.mem.eql(u8, a, "-m");
        const takes_value = is_body or std.mem.eql(u8, a, "--file") or std.mem.eql(u8, a, "--depends");
        if (takes_value) {
            if (i + 1 >= args.len) cli.fail(io, "{s} needs a value", .{a});
            i += 1;
            if (is_body) {
                body = args[i];
            } else if (std.mem.eql(u8, a, "--file")) {
                file = args[i];
            } else {
                depends_arg = args[i];
            }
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
    const draft: Draft = if (file) |path| blk: {
        if (title != null or body != null) cli.fail(io, "--file gives the title and body; do not pass them too", .{});
        const c = try readDraftFile(allocator, io, path);
        file_content = c;
        break :blk parseDraft(c) orelse
            cli.fail(io, "{s}: the first line must be \"# Title\"", .{path});
    } else .{
        .title = title orelse cli.fail(io, "{s}", .{create_usage}),
        .body = body orelse default_body,
    };

    const depends = try parseDepends(allocator, io, depends_arg orelse "");
    defer allocator.free(depends);

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    var config_lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer config_lk.release();
    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    try addIssue(allocator, io, &cfg, draft, depends);
}

fn import(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue import <file>...", .{});

    // Read and check every file before creating anything.
    const contents = try allocator.alloc([]u8, args.len);
    var read_count: usize = 0;
    defer {
        for (contents[0..read_count]) |c| allocator.free(c);
        allocator.free(contents);
    }
    const drafts = try allocator.alloc(Draft, args.len);
    defer allocator.free(drafts);
    for (args, 0..) |path, k| {
        if (path.len > 0 and path[0] == '-') cli.fail(io, "unknown option: {s} (usage: lh issue import <file>...)", .{path});
        contents[k] = try readDraftFile(allocator, io, path);
        read_count += 1;
        drafts[k] = parseDraft(contents[k]) orelse
            cli.fail(io, "{s}: the first line must be \"# Title\"; nothing was imported", .{path});
    }

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();
    var config_lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer config_lk.release();
    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    for (drafts) |d| try addIssue(allocator, io, &cfg, d, "");
}

fn readDraftFile(allocator: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    const full = try paths.fromInvocation(allocator, path);
    defer allocator.free(full);
    return Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(1 << 20)) catch |err|
        cli.fail(io, "cannot read {s}: {s}", .{ path, @errorName(err) });
}

/// Title from the first non-blank line "# Title", body from the rest. Null if
/// that line is not a single "# " heading with a title.
fn parseDraft(content: []const u8) ?Draft {
    var rest = content;
    while (rest.len > 0) {
        const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
        const line = std.mem.trim(u8, rest[0..end], " \t\r");
        const next = if (end < rest.len) rest[end + 1 ..] else rest[end..];
        if (line.len == 0) {
            rest = next;
            continue;
        }
        if (!std.mem.startsWith(u8, line, "# ")) return null;
        const title = std.mem.trim(u8, line[2..], " \t");
        if (title.len == 0 or hasControlChar(title)) return null;
        const body = std.mem.trim(u8, next, " \t\r\n");
        return .{ .title = title, .body = if (body.len == 0) default_body else body };
    }
    return null;
}

test parseDraft {
    const d = parseDraft("\n# Add login\r\n\nForm and\nvalidation\n\n") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Add login", d.title);
    try std.testing.expectEqualStrings("Form and\nvalidation", d.body);
    const only = parseDraft("# Title only\n") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings(default_body, only.body);
    try std.testing.expect(parseDraft("Title\nbody") == null);
    try std.testing.expect(parseDraft("## Sub\n") == null);
    try std.testing.expect(parseDraft("#  \n") == null);
    try std.testing.expect(parseDraft("") == null);
}

/// "3,5" -> "003, 005". Every id must name an existing issue. Caller owns the result.
fn parseDepends(allocator: std.mem.Allocator, io: Io, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.splitScalar(u8, text, ',');
    while (it.next()) |raw| {
        const part = std.mem.trim(u8, raw, " \t#");
        if (part.len == 0) continue;
        var buf: ids.Buf = undefined;
        const id = ids.normalize(&buf, part) catch cli.fail(io, "invalid issue id in --depends: {s}", .{part});
        const path = try issues.find(allocator, io, id) orelse cli.fail(io, "--depends: issue #{s} not found", .{id});
        allocator.free(path);
        if (out.items.len > 0) try out.appendSlice(allocator, ", ");
        try out.appendSlice(allocator, id);
    }
    return out.toOwnedSlice(allocator);
}

/// Write a new open issue with the next id and advance next_issue_id.
/// The caller holds the issue lock. `depends` is "003, 005" or "".
fn addIssue(allocator: std.mem.Allocator, io: Io, cfg: *config_mod.Config, draft_in: Draft, depends: []const u8) !void {
    const title = std.mem.trim(u8, draft_in.title, " \t");
    if (title.len == 0 or hasControlChar(title)) cli.fail(io, "the title must be a single non-empty line", .{});
    const draft: Draft = .{ .title = title, .body = draft_in.body };

    const id = cfg.next_issue_id;
    var id_buf: ids.Buf = undefined;
    const id_str = ids.format(&id_buf, id);

    if (try issues.find(allocator, io, id_str)) |existing| {
        defer allocator.free(existing);
        cli.fail(io, "{s} already uses #{s}; set a free id with `lh config set next_issue_id <n>`", .{ existing, id_str });
    }

    const slug = try toSlug(allocator, draft.title);
    defer allocator.free(slug);
    const filename = try std.fmt.allocPrint(allocator, "{s}/{s}-{s}.md", .{ issues.open_dir, id_str, slug });
    defer allocator.free(filename);

    // branch and base are filled in by `lh issue start`.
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
    , .{ id_str, draft.title, &date.today(allocator, io), depends, draft.title, draft.body });
    defer allocator.free(issue_content);

    try Io.Dir.cwd().createDirPath(io, issues.open_dir);
    try Io.Dir.cwd().writeFile(io, .{
        .sub_path = filename,
        .data = issue_content,
        .flags = .{ .exclusive = true },
    });

    cfg.next_issue_id = id + 1;
    try config_mod.write(io, config_path, cfg.*);

    try cli.print(io, "Created issue #{s}: {s}\nFile: {s}\n", .{ id_str, draft.title, filename });
    if (depends.len > 0) try cli.print(io, "Depends on: {s}\n", .{depends});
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

fn start(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const start_usage = "usage: lh issue start <id> [--from <branch>]";
    if (args.len == 0 or args[0].len == 0 or args[0][0] == '-') cli.fail(io, "{s}", .{start_usage});
    var from: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--from") and i + 1 < args.len) {
            from = args[i + 1];
            i += 1;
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

    // 001-add-login.md -> feature/issue-001-add-login
    const name = std.fs.path.basename(path);
    const branch = try std.fmt.allocPrint(allocator, "feature/issue-{s}", .{name[0 .. name.len - 3]});
    defer allocator.free(branch);

    if (try git.hasTrackedChanges(allocator, io)) {
        cli.fail(io, "commit or stash your changes first: lh issue start switches to {s}", .{branch});
    }

    if (try git.branchExists(allocator, io, branch)) {
        if (from != null) cli.fail(io, "{s} already exists; --from only applies when it is created", .{branch});
        var r = try git.run(allocator, io, &.{ "switch", branch });
        defer r.deinit(allocator);
        if (!r.success()) cli.fail(io, "git switch {s} failed: {s}", .{ branch, std.mem.trim(u8, r.stderr, " \r\n") });
        try cli.print(io, "Switched to {s}\n", .{branch});
        return;
    }

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);
    const base = from orelse try issues.defaultBase(allocator, io, cfg.base_branch) orelse
        cli.fail(io, "no base branch: run `lh config set base_branch <branch>` or pass --from <branch>", .{});
    if (!try git.isValidBranchName(allocator, io, base) or !try git.branchExists(allocator, io, base)) {
        cli.fail(io, "base branch {s} does not exist or has no commits", .{base});
    }

    var r = try git.run(allocator, io, &.{ "switch", "-c", branch, base });
    defer r.deinit(allocator);
    if (!r.success()) cli.fail(io, "git switch -c {s} failed: {s}", .{ branch, std.mem.trim(u8, r.stderr, " \r\n") });

    // Record where the branch came from; lh review start diffs against it.
    var updated: []const u8 = content;
    var owned: [2]?[]u8 = .{ null, null };
    defer for (owned) |o| if (o) |x| allocator.free(x);
    for ([_][2][]const u8{ .{ "branch", branch }, .{ "base", base } }, 0..) |fv, k| {
        if (try issues.setFrontmatterField(allocator, updated, fv[0], fv[1])) |next| {
            owned[k] = next;
            updated = next;
        }
    }
    if (updated.ptr != content.ptr) try files.writeAtomic(io, path, updated);

    try cli.print(io, "Created branch {s} from {s} and switched to it\n", .{ branch, base });
}

fn list(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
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

fn show(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue show <id>", .{});

    const path = try issues.find(allocator, io, args[0]) orelse cli.fail(io, "issue #{s} not found", .{args[0]});
    defer allocator.free(path);

    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(16 << 20));
    defer allocator.free(content);

    try cli.write(io, content);
}

/// Move an issue between open/, blocked/ and closed/, set its status to the
/// destination directory name, and optionally append a dated note.
fn move(allocator: std.mem.Allocator, io: Io, id_text: []const u8, from: []const u8, to: []const u8, note: ?[]const u8) !void {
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

    if (note) |text| try appendComment(allocator, io, dest_path, text);

    try cli.print(io, "Moved issue #{s} to {s}\n", .{ id_text, dest_path });
}

fn comment(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 2) cli.fail(io, "usage: lh issue comment <id> <message>", .{});

    const path = try issues.find(allocator, io, args[0]) orelse cli.fail(io, "issue #{s} not found", .{args[0]});
    defer allocator.free(path);

    try appendComment(allocator, io, path, args[1]);
    try cli.print(io, "Added comment to issue #{s}\n", .{args[0]});
}

fn appendComment(allocator: std.mem.Allocator, io: Io, path: []const u8, text: []const u8) !void {
    const entry = try std.fmt.allocPrint(allocator, "\n### {s}\n\n{s}\n", .{ &date.today(allocator, io), text });
    defer allocator.free(entry);
    try files.append(io, path, entry);
}

// --- helpers ---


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
