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
            \\  create <title> [--body <text>] [--from <branch>]
            \\                                 Create an issue and a branch for it from
            \\                                 base_branch (or <branch>) and switch to it
            \\  list [--all|--blocked]         List issues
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

fn create(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue create <title> [--body <text>] [--from <branch>]", .{});

    const title = std.mem.trim(u8, args[0], " \t");
    if (title.len == 0 or hasControlChar(title)) cli.fail(io, "the title must be a single non-empty line", .{});

    var body: []const u8 = "(describe the issue here)";
    var from: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if ((std.mem.eql(u8, args[i], "--body") or std.mem.eql(u8, args[i], "-m")) and i + 1 < args.len) {
            body = args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--from") and i + 1 < args.len) {
            from = args[i + 1];
            i += 1;
        } else {
            cli.fail(io, "unknown argument: {s}", .{args[i]});
        }
    }

    const slug = try toSlug(allocator, title);
    defer allocator.free(slug);

    const config_path = lh ++ "/config";

    var lk = try lock_mod.Lock.acquire(io, lock_path);
    defer lk.release();

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    const id = cfg.next_issue_id;
    var id_buf: ids.Buf = undefined;
    const id_str = ids.format(&id_buf, id);

    if (try issues.find(allocator, io, id_str)) |existing| {
        defer allocator.free(existing);
        cli.fail(io, "{s} already uses #{s}; fix next_issue_id in {s}", .{ existing, id_str, config_path });
    }

    const filename = try std.fmt.allocPrint(allocator, "{s}/{s}-{s}.md", .{ issues.open_dir, id_str, slug });
    defer allocator.free(filename);

    const branch_name = try std.fmt.allocPrint(allocator, "feature/issue-{s}-{s}", .{ id_str, slug });
    defer allocator.free(branch_name);

    const base = from orelse try issues.defaultBase(allocator, io, cfg.base_branch) orelse
        cli.fail(io, "no base branch: set base_branch in {s} or pass --from <branch>", .{config_path});
    if (!try git.isValidBranchName(allocator, io, base) or !try git.branchExists(allocator, io, base)) {
        cli.fail(io, "base branch {s} does not exist or has no commits", .{base});
    }
    if (try git.hasTrackedChanges(allocator, io)) {
        cli.fail(io, "commit or stash your changes first: lh issue create switches to a new branch from {s}", .{base});
    }

    // Create the branch first, so a failure leaves nothing behind.
    var git_result = try git.run(allocator, io, &.{ "switch", "-c", branch_name, base });
    defer git_result.deinit(allocator);
    if (!git_result.success()) {
        cli.fail(io, "git switch -c {s} failed: {s}", .{ branch_name, std.mem.trim(u8, git_result.stderr, " \r\n") });
    }

    const issue_content = try std.fmt.allocPrint(allocator,
        \\---
        \\id: {s}
        \\title: {s}
        \\status: open
        \\created: {s}
        \\branch: {s}
        \\base: {s}
        \\---
        \\
        \\# {s}
        \\
        \\## Description
        \\
        \\{s}
        \\
    , .{ id_str, title, &date.today(allocator, io), branch_name, base, title, body });
    defer allocator.free(issue_content);

    try Io.Dir.cwd().writeFile(io, .{
        .sub_path = filename,
        .data = issue_content,
        .flags = .{ .exclusive = true },
    });

    cfg.next_issue_id = id + 1;
    try config_mod.write(io, config_path, cfg);

    try cli.print(io, "Created issue #{s}: {s}\nBranch: {s} (from {s})\nFile:   {s}\n", .{ id_str, title, branch_name, base, filename });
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

/// One "#001  open    Title" line per issue in dir_path, sorted by id.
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

        try w.print("#{s}  {s: <8}{s}\n", .{ id_part, status, title });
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
