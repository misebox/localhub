const std = @import("std");
const config_mod = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const lock_mod = @import("../lib/lock.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try out_file().writeAll(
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
        try create(allocator, rest);
    } else if (std.mem.eql(u8, sub, "list")) {
        try list(allocator, rest);
    } else if (std.mem.eql(u8, sub, "show")) {
        try show(allocator, rest);
    } else if (std.mem.eql(u8, sub, "close")) {
        try close(allocator, rest);
    } else if (std.mem.eql(u8, sub, "comment")) {
        try comment(allocator, rest);
    } else if (std.mem.eql(u8, sub, "block")) {
        try block(allocator, rest);
    } else if (std.mem.eql(u8, sub, "unblock")) {
        try unblock(allocator, rest);
    } else {
        try err_file().writeAll("[lh] error: unknown issue subcommand\n");
        std.process.exit(1);
    }
}

fn create(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh issue create <title> [--body <text>]\n");
        std.process.exit(1);
    }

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
    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/issue.lock");
    defer lk.release();

    var cfg = try config_mod.read(allocator, config_path);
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

    try std.fs.cwd().writeFile(.{ .sub_path = filename, .data = issue_content });

    // Update config
    cfg.next_issue_id = id + 1;
    try config_mod.write(config_path, cfg);

    // Create branch
    var git_result = try git.run(allocator, &.{ "switch", "-c", branch_name });
    defer git_result.deinit(allocator);

    // Output
    var buf: [512]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Created issue #{d:0>3}: {s}\nBranch: {s}\nFile:   {s}\n", .{ id, title, branch_name, filename });
    try w.interface.flush();
}

fn list(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    var show_all = false;
    var show_blocked = false;
    for (args) |a| {
        if (std.mem.eql(u8, a, "--all")) show_all = true;
        if (std.mem.eql(u8, a, "--blocked")) show_blocked = true;
    }

    var buf: [4096]u8 = undefined;
    var w = out_file().writer(&buf);

    if (show_blocked) {
        // Only blocked issues
        try listDir(allocator, &w, lh ++ "/issues/blocked", "blocked");
    } else if (show_all) {
        // All issues
        try listDir(allocator, &w, lh ++ "/issues/open", "open");
        try listDir(allocator, &w, lh ++ "/issues/blocked", "blocked");
        try listDir(allocator, &w, lh ++ "/issues/closed", "closed");
    } else {
        // Default: open only
        try listDir(allocator, &w, lh ++ "/issues/open", "open");
    }

    try w.interface.flush();
}

fn listDir(allocator: std.mem.Allocator, w: anytype, dir_path: []const u8, status: []const u8) !void {
    var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch return;
    defer dir.close();

    var iter = dir.iterate();
    while (try iter.next()) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".md")) continue;

        // Parse ID and title from filename: 001-slug.md
        const name = entry.name[0 .. entry.name.len - 3]; // strip .md
        const dash_pos = std.mem.indexOfScalar(u8, name, '-') orelse continue;
        const id_part = name[0..dash_pos];

        // Read title from frontmatter
        const full_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
        defer allocator.free(full_path);

        const title = readFrontmatterField(allocator, full_path, "title") catch name[dash_pos + 1 ..];
        defer if (!std.mem.eql(u8, title, name[dash_pos + 1 ..])) allocator.free(title);

        try w.interface.print("#{s}  {s: <8}{s}\n", .{ id_part, status, title });
    }
}

fn show(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh issue show <id>\n");
        std.process.exit(1);
    }

    const id_str = args[0];
    const path = try findIssueFile(allocator, id_str);
    defer allocator.free(path);

    const content = try std.fs.cwd().readFileAlloc(allocator, path, 65536);
    defer allocator.free(content);

    try out_file().writeAll(content);
}

fn close(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh issue close <id>\n");
        std.process.exit(1);
    }

    const id_str = args[0];

    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/issue.lock");
    defer lk.release();

    // Find the issue file in open/
    const src_path = findIssueInDir(allocator, lh ++ "/issues/open", id_str) catch {
        try err_file().writeAll("[lh] error: issue not found in open/\n");
        std.process.exit(1);
    };
    defer allocator.free(src_path);

    // Extract filename from path
    const basename = std.fs.path.basename(src_path);
    const dest_path = try std.fmt.allocPrint(allocator, "{s}/issues/closed/{s}", .{ lh, basename });
    defer allocator.free(dest_path);

    // Move file: rename
    try std.fs.cwd().rename(src_path, dest_path);

    var buf: [256]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Closed issue #{s}\nMoved to: {s}\n", .{ id_str, dest_path });
    try w.interface.flush();
}

fn comment(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 2) {
        try err_file().writeAll("[lh] error: usage: lh issue comment <id> <message>\n");
        std.process.exit(1);
    }

    const id_str = args[0];
    const message: []const u8 = args[1];

    const path = try findIssueFile(allocator, id_str);
    defer allocator.free(path);

    const file = try std.fs.cwd().openFile(path, .{ .mode = .read_write });
    defer file.close();

    try file.seekFromEnd(0);

    var buf: [1024]u8 = undefined;
    var w = file.writer(&buf);
    try w.interface.print("\n### {s}\n\n{s}\n", .{ today(), message });
    try w.interface.flush();

    var out_buf: [256]u8 = undefined;
    var out_w = out_file().writer(&out_buf);
    try out_w.interface.print("Added comment to issue #{s}\n", .{id_str});
    try out_w.interface.flush();
}

fn block(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 2) {
        try err_file().writeAll("[lh] error: usage: lh issue block <id> <reason>\n");
        std.process.exit(1);
    }

    const id_str = args[0];
    const reason: []const u8 = args[1];

    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/issue.lock");
    defer lk.release();

    // Ensure blocked/ exists (for older projects)
    std.fs.cwd().makePath(lh ++ "/issues/blocked") catch {};

    // Find issue in open/
    const src_path = findIssueInDir(allocator, lh ++ "/issues/open", id_str) catch {
        try err_file().writeAll("[lh] error: issue not found in open/\n");
        std.process.exit(1);
    };
    defer allocator.free(src_path);

    const basename = std.fs.path.basename(src_path);
    const dest_path = try std.fmt.allocPrint(allocator, "{s}/issues/blocked/{s}", .{ lh, basename });
    defer allocator.free(dest_path);

    try std.fs.cwd().rename(src_path, dest_path);

    // Append block reason as comment
    const file = try std.fs.cwd().openFile(dest_path, .{ .mode = .read_write });
    defer file.close();
    try file.seekFromEnd(0);

    var fbuf: [1024]u8 = undefined;
    var fw = file.writer(&fbuf);
    try fw.interface.print("\n### {s}\n\nBlocked: {s}\n", .{ today(), reason });
    try fw.interface.flush();

    var buf: [256]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Blocked issue #{s}: {s}\n", .{ id_str, reason });
    try w.interface.flush();
}

fn unblock(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try err_file().writeAll("[lh] error: usage: lh issue unblock <id>\n");
        std.process.exit(1);
    }

    const id_str = args[0];

    var lk = try lock_mod.Lock.acquire(lh ++ "/tmp/issue.lock");
    defer lk.release();

    // Find issue in blocked/
    const src_path = findIssueInDir(allocator, lh ++ "/issues/blocked", id_str) catch {
        try err_file().writeAll("[lh] error: issue not found in blocked/\n");
        std.process.exit(1);
    };
    defer allocator.free(src_path);

    const basename = std.fs.path.basename(src_path);
    const dest_path = try std.fmt.allocPrint(allocator, "{s}/issues/open/{s}", .{ lh, basename });
    defer allocator.free(dest_path);

    try std.fs.cwd().rename(src_path, dest_path);

    // Append unblock comment
    const file = try std.fs.cwd().openFile(dest_path, .{ .mode = .read_write });
    defer file.close();
    try file.seekFromEnd(0);

    var fbuf: [1024]u8 = undefined;
    var fw = file.writer(&fbuf);
    try fw.interface.print("\n### {s}\n\nUnblocked\n", .{today()});
    try fw.interface.flush();

    var buf: [256]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print("Unblocked issue #{s}\n", .{id_str});
    try w.interface.flush();
}

// --- helpers ---

fn findIssueFile(allocator: std.mem.Allocator, id_str: []const u8) ![]const u8 {
    // Try open/ first, then blocked/, then closed/
    return findIssueInDir(allocator, lh ++ "/issues/open", id_str) catch
        findIssueInDir(allocator, lh ++ "/issues/blocked", id_str) catch
        findIssueInDir(allocator, lh ++ "/issues/closed", id_str) catch
        error.IssueNotFound;
}

fn findIssueInDir(allocator: std.mem.Allocator, dir_path: []const u8, id_str: []const u8) ![]const u8 {
    // Normalize id to 3-digit format
    const id_num = std.fmt.parseInt(u32, id_str, 10) catch return error.InvalidIssueId;
    var id_buf: [3]u8 = undefined;
    const normalized_id = try std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num});

    var dir = try std.fs.cwd().openDir(dir_path, .{ .iterate = true });
    defer dir.close();

    var iter = dir.iterate();
    while (try iter.next()) |entry| {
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

fn readFrontmatterField(allocator: std.mem.Allocator, file_path: []const u8, field: []const u8) ![]const u8 {
    const content = try std.fs.cwd().readFileAlloc(allocator, file_path, 8192);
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
