const std = @import("std");
const config = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");
const update_cmd = @import("update.zig");

const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    // Check if already initialized
    if (std.fs.cwd().statFile(paths.localhub_dir)) |stat| {
        if (stat.kind == .directory) {
            try err_file().writeAll("[lh] error: .localhub/ already exists (use `lh update` to refresh setup)\n");
            std.process.exit(1);
        }
    } else |_| {}

    // Determine repository name: use arg or infer from cwd
    const repo_name: []const u8 = if (args.len > 0)
        args[0]
    else
        inferRepoName(allocator) catch "project";

    // Create directory structure (update also ensures dirs, but init needs them for config write)
    const dirs = [_][]const u8{
        paths.localhub_dir ++ "/issues/open",
        paths.localhub_dir ++ "/issues/closed",
        paths.localhub_dir ++ "/issues/blocked",
        paths.localhub_dir ++ "/reviews/active",
        paths.localhub_dir ++ "/reviews/done",
        paths.localhub_dir ++ "/memory",
        paths.localhub_dir ++ "/tmp",
        paths.localhub_dir ++ "/cache",
    };
    for (dirs) |dir| {
        try std.fs.cwd().makePath(dir);
    }

    // Write config
    try config.write(paths.localhub_dir ++ "/config", .{
        .repository_name = repo_name,
        .version = "0.1.0",
        .next_issue_id = 1,
        .next_review_id = 1,
    });

    // Write .localhub/.gitignore
    try std.fs.cwd().writeFile(.{
        .sub_path = paths.localhub_dir ++ "/.gitignore",
        .data = "cache/\ntmp/\n*.lock\n",
    });

    // Write empty patterns.jsonl
    try std.fs.cwd().writeFile(.{
        .sub_path = paths.localhub_dir ++ "/memory/patterns.jsonl",
        .data = "",
    });

    // Initialize bare repo
    var bare_result = try git.run(allocator, &.{ "init", "--bare", paths.localhub_dir ++ "/local.git" });
    defer bare_result.deinit(allocator);
    if (!bare_result.success()) {
        try err_file().writeAll("[lh] error: failed to create bare repo\n");
        std.process.exit(1);
    }

    // Add remote "local"
    var remote_result = try git.run(allocator, &.{ "remote", "add", "local", paths.localhub_dir ++ "/local.git" });
    defer remote_result.deinit(allocator);

    // Push current branch to local
    var push_result = try git.run(allocator, &.{ "push", "local", "HEAD" });
    defer push_result.deinit(allocator);

    // Append .localhub/ to project .gitignore
    try appendToGitignore();

    // Print success
    var buf: [1024]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print(
        \\[localhub] Initialized .localhub/ for {s}
        \\  Bare repo: .localhub/local.git/ (remote "local")
        \\  Issues:    .localhub/issues/{{open,closed,blocked}}/
        \\  Reviews:   .localhub/reviews/{{active,done}}/
        \\  Memory:    .localhub/memory/patterns.jsonl
        \\
    , .{repo_name});
    try w.interface.flush();

    // Install hooks, commands, CLAUDE.md
    try out_file().writeAll("\n");
    try update_cmd.run(allocator, &.{});

    try out_file().writeAll("\nNext steps:\n  lh issue create \"Your first issue\"\n  lh status\n");
}

fn inferRepoName(allocator: std.mem.Allocator) ![]const u8 {
    const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(cwd);
    return std.fs.path.basename(cwd);
}

fn appendToGitignore() !void {
    const entry = ".localhub/\n";

    const existing = std.fs.cwd().readFileAlloc(std.heap.page_allocator, ".gitignore", 65536) catch {
        try std.fs.cwd().writeFile(.{ .sub_path = ".gitignore", .data = entry });
        return;
    };
    defer std.heap.page_allocator.free(existing);

    if (std.mem.indexOf(u8, existing, ".localhub/") != null) return;

    const file = try std.fs.cwd().openFile(".gitignore", .{ .mode = .read_write });
    defer file.close();

    try file.seekFromEnd(0);

    if (existing.len > 0 and existing[existing.len - 1] != '\n') {
        try file.writeAll("\n");
    }
    try file.writeAll(entry);
}
