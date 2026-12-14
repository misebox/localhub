const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try cli.write(io,
            \\Usage: lh issue <subcommand> [args]
            \\
            \\Subcommands:
            \\  create <title> [--body <text>]  Create a new issue
            \\  list [--all|--blocked]         List issues
            \\  show <id>                      Show issue details
            \\  close <id>                     Close an issue
            \\  comment <id> <msg>             Add a comment
            \\  block <id> <reason>            Block an issue
            \\  unblock <id>                   Unblock an issue
            \\
        );
        return;
    }

    const sub = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, sub, "create")) {
        try create(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try list(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "show")) {
        try show(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "close")) {
        try close(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "comment")) {
        try comment(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "block")) {
        try block(allocator, io, rest);
    } else if (std.mem.eql(u8, sub, "unblock")) {
        try unblock(allocator, io, rest);
    } else {
        cli.fail(io, "unknown issue subcommand", .{});
    }
}

fn create(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue create <title> [--body <text>]", .{});

    const title: []const u8 = args[0];

    // Parse --body / -m flag
    var body: []const u8 = "(describe the issue here)";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if ((std.mem.eql(u8, args[i], "--body") or std.mem.eql(u8, args[i], "-m")) and i + 1 < args.len) {
            body = args[i + 1];
            i += 1;
        }
    }
    const slug = try toSlug(allocator, title);
    defer allocator.free(slug);

    const config_path = lh ++ "/config";

    // Lock and read config
    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/issue.lock");
    defer lk.release();

    var cfg = try config_mod.read(allocator, io, config_path);
    defer cfg.deinit(allocator);

    const id = cfg.next_issue_id;

    // Build file path: .localhub/issues/open/001-slug.md
    var id_buf: [3]u8 = undefined;
    const id_str = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id});

    const filename = try std.fmt.allocPrint(allocator, "{s}/issues/open/{s}-{s}.md", .{ lh, id_str, slug });
    defer allocator.free(filename);

    const branch_name = try std.fmt.allocPrint(allocator, "feature/issue-{s}-{s}", .{ id_str, slug });
    defer allocator.free(branch_name);

    // Write issue file
    const issue_content = try std.fmt.allocPrint(allocator,
        \\---
        \\id: {d:0>3}
        \\title: {s}
        \\status: open
        \\created: {s}
        \\branch: {s}
        \\---
        \\
        \\# {s}
        \\
        \\## Description
        \\
        \\{s}
        \\
    , .{ id, title, today(), branch_name, title, body });
    defer allocator.free(issue_content);

    try Io.Dir.cwd().writeFile(io, .{ .sub_path = filename, .data = issue_content });

    // Update config
    cfg.next_issue_id = id + 1;
    try config_mod.write(io, config_path, cfg);

    // Create branch
    var git_result = try git.run(allocator, io, &.{ "switch", "-c", branch_name });
    defer git_result.deinit(allocator);

    try cli.print(io, "Created issue #{d:0>3}: {s}\nBranch: {s}\nFile:   {s}\n", .{ id, title, branch_name, filename });
}

fn list(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    var show_all = false;
    var show_blocked = false;
    for (args) |a| {
        if (std.mem.eql(u8, a, "--all")) show_all = true;
        if (std.mem.eql(u8, a, "--blocked")) show_blocked = true;
    }

    var buf: [4096]u8 = undefined;
    var fw = cli.stdoutWriter(io, &buf);
    const w = &fw.interface;

    if (show_blocked) {
        try listDir(allocator, io, w, lh ++ "/issues/blocked", "blocked");
    } else if (show_all) {
        try listDir(allocator, io, w, lh ++ "/issues/open", "open");
        try listDir(allocator, io, w, lh ++ "/issues/blocked", "blocked");
        try listDir(allocator, io, w, lh ++ "/issues/closed", "closed");
    } else {
        try listDir(allocator, io, w, lh ++ "/issues/open", "open");
    }

    try w.flush();
}

fn listDir(allocator: std.mem.Allocator, io: Io, w: *Io.Writer, dir_path: []const u8, status: []const u8) !void {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".md")) continue;

        // Parse ID and title from filename: 001-slug.md
        const name = entry.name[0 .. entry.name.len - 3];
        const dash_pos = std.mem.findScalar(u8, name, '-') orelse continue;
        const id_part = name[0..dash_pos];

        // Read title from frontmatter
        const full_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
        defer allocator.free(full_path);

        const title = readFrontmatterField(allocator, io, full_path, "title") catch name[dash_pos + 1 ..];
        defer if (!std.mem.eql(u8, title, name[dash_pos + 1 ..])) allocator.free(title);

        try w.print("#{s}  {s: <8}{s}\n", .{ id_part, status, title });
    }
}

fn show(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue show <id>", .{});

    const path = try findIssueFile(allocator, io, args[0]);
    defer allocator.free(path);

    const content = try Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(65536));
    defer allocator.free(content);

    try cli.write(io, content);
}

fn close(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue close <id>", .{});

    const id_str = args[0];

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/issue.lock");
    defer lk.release();

    const src_path = findIssueInDir(allocator, io, lh ++ "/issues/open", id_str) catch
        cli.fail(io, "issue not found in open/", .{});
    defer allocator.free(src_path);

    const dest_path = try std.fmt.allocPrint(allocator, "{s}/issues/closed/{s}", .{ lh, std.fs.path.basename(src_path) });
    defer allocator.free(dest_path);

    try Io.Dir.rename(.cwd(), src_path, .cwd(), dest_path, io);

    try cli.print(io, "Closed issue #{s}\nMoved to: {s}\n", .{ id_str, dest_path });
}

fn comment(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 2) cli.fail(io, "usage: lh issue comment <id> <message>", .{});

    const id_str = args[0];
    const message: []const u8 = args[1];

    const path = try findIssueFile(allocator, io, id_str);
    defer allocator.free(path);

    const text = try std.fmt.allocPrint(allocator, "\n### {s}\n\n{s}\n", .{ today(), message });
    defer allocator.free(text);
    try files.append(io, path, text);

    try cli.print(io, "Added comment to issue #{s}\n", .{id_str});
}

fn block(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len < 2) cli.fail(io, "usage: lh issue block <id> <reason>", .{});

    const id_str = args[0];
    const reason: []const u8 = args[1];

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/issue.lock");
    defer lk.release();

    // Ensure blocked/ exists (for older projects)
    try Io.Dir.cwd().createDirPath(io, lh ++ "/issues/blocked");

    const src_path = findIssueInDir(allocator, io, lh ++ "/issues/open", id_str) catch
        cli.fail(io, "issue not found in open/", .{});
    defer allocator.free(src_path);

    const dest_path = try std.fmt.allocPrint(allocator, "{s}/issues/blocked/{s}", .{ lh, std.fs.path.basename(src_path) });
    defer allocator.free(dest_path);

    try Io.Dir.rename(.cwd(), src_path, .cwd(), dest_path, io);

    const text = try std.fmt.allocPrint(allocator, "\n### {s}\n\nBlocked: {s}\n", .{ today(), reason });
    defer allocator.free(text);
    try files.append(io, dest_path, text);

    try cli.print(io, "Blocked issue #{s}: {s}\n", .{ id_str, reason });
}

fn unblock(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) cli.fail(io, "usage: lh issue unblock <id>", .{});

    const id_str = args[0];

    var lk = try lock_mod.Lock.acquire(io, lh ++ "/tmp/issue.lock");
    defer lk.release();

    const src_path = findIssueInDir(allocator, io, lh ++ "/issues/blocked", id_str) catch
        cli.fail(io, "issue not found in blocked/", .{});
    defer allocator.free(src_path);

    const dest_path = try std.fmt.allocPrint(allocator, "{s}/issues/open/{s}", .{ lh, std.fs.path.basename(src_path) });
    defer allocator.free(dest_path);

    try Io.Dir.rename(.cwd(), src_path, .cwd(), dest_path, io);

    const text = try std.fmt.allocPrint(allocator, "\n### {s}\n\nUnblocked\n", .{today()});
    defer allocator.free(text);
    try files.append(io, dest_path, text);

    try cli.print(io, "Unblocked issue #{s}\n", .{id_str});
}

// --- helpers ---

fn findIssueFile(allocator: std.mem.Allocator, io: Io, id_str: []const u8) ![]const u8 {
    // Try open/ first, then blocked/, then closed/
    return findIssueInDir(allocator, io, lh ++ "/issues/open", id_str) catch
        findIssueInDir(allocator, io, lh ++ "/issues/blocked", id_str) catch
        findIssueInDir(allocator, io, lh ++ "/issues/closed", id_str) catch
        error.IssueNotFound;
}

fn findIssueInDir(allocator: std.mem.Allocator, io: Io, dir_path: []const u8, id_str: []const u8) ![]const u8 {
    // Normalize id to 3-digit format
    const id_num = std.fmt.parseInt(u32, id_str, 10) catch return error.InvalidIssueId;
    var id_buf: [3]u8 = undefined;
    const normalized_id = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num});

    var dir = try Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (std.mem.startsWith(u8, entry.name, normalized_id) and
            entry.name.len > normalized_id.len and
            entry.name[normalized_id.len] == '-')
        {
            return std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
        }
    }

    return error.IssueNotFound;
}

fn readFrontmatterField(allocator: std.mem.Allocator, io: Io, file_path: []const u8, field: []const u8) ![]const u8 {
    const content = try Io.Dir.cwd().readFileAlloc(io, file_path, allocator, .limited(8192));
    defer allocator.free(content);

    const prefix = try std.fmt.allocPrint(allocator, "{s}: ", .{field});
    defer allocator.free(prefix);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, prefix)) {
            return try allocator.dupe(u8, trimmed[prefix.len..]);
        }
        // Stop at end of frontmatter
        if (std.mem.eql(u8, trimmed, "---") and lines.index.? > 4) break;
    }

    return error.FieldNotFound;
}

fn toSlug(allocator: std.mem.Allocator, title: []const u8) ![]const u8 {
    var slug = try allocator.alloc(u8, title.len);
    var len: usize = 0;
    var prev_dash = false;

    for (title) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            slug[len] = std.ascii.toLower(c);
            len += 1;
            prev_dash = false;
        } else if (!prev_dash and len > 0) {
            slug[len] = '-';
            len += 1;
            prev_dash = true;
        }
    }

    // Trim trailing dash
    if (len > 0 and slug[len - 1] == '-') len -= 1;

    if (len == 0) {
        allocator.free(slug);
        return try allocator.dupe(u8, "untitled");
    }

    return allocator.realloc(slug, len) catch slug[0..len];
}

fn today() []const u8 {
    // Use compile-time fallback for now; proper implementation with epoch seconds later
    return "2026-03-04";
}
