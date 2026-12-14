const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");
const update_cmd = @import("update.zig");

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len > 1) cli.fail(io, "too many arguments (usage: lh init [name])", .{});
    if (args.len == 1 and std.mem.startsWith(u8, args[0], "-")) {
        cli.fail(io, "unknown option: {s} (usage: lh init [name])", .{args[0]});
    }

    const cwd = Io.Dir.cwd();
    const cwd_path = try std.process.currentPathAlloc(io, allocator);
    defer allocator.free(cwd_path);

    // Check everything before writing anything
    if (try paths.findProjectRoot(allocator, io)) |root| {
        defer allocator.free(root);
        cli.fail(io, "already a localhub project: {s} (use `lh update` to refresh setup)", .{root});
    }
    const toplevel = git.runOrFail(allocator, io, &.{ "rev-parse", "--show-toplevel" }) catch
        cli.fail(io, "not a git repository (run `git init` first)", .{});
    defer allocator.free(toplevel);
    const repo_root = std.mem.trim(u8, toplevel, "\r\n");
    if (!std.mem.eql(u8, repo_root, cwd_path)) {
        cli.fail(io, "run `lh init` at the repository root: {s}", .{repo_root});
    }

    // Determine repository name: use arg or infer from cwd
    const repo_name: []const u8 = if (args.len > 0) args[0] else std.fs.path.basename(cwd_path);
    for (repo_name) |c| {
        if (std.ascii.isControl(c)) cli.fail(io, "the repository name must be a single line", .{});
    }

    // New issue branches start from the branch checked out now.
    const base_branch = try git.currentBranch(allocator, io) orelse
        cli.fail(io, "HEAD is detached: switch to the branch issues should start from, then run `lh init`", .{});
    defer allocator.free(base_branch);

    // Create directory structure (update also ensures dirs, but init needs them for config write)
    for (update_cmd.data_dirs) |dir| {
        try cwd.createDirPath(io, dir);
    }

    // Write config
    try config.write(io, paths.localhub_dir ++ "/config", .{
        .repository_name = repo_name,
        .version = @import("build_options").version,
        .base_branch = base_branch,
        .next_issue_id = 1,
        .next_review_id = 1,
    });

    // Write .localhub/.gitignore
    try cwd.writeFile(io, .{
        .sub_path = paths.localhub_dir ++ "/.gitignore",
        .data = "cache/\ntmp/\n*.lock\n",
    });

    // Write empty patterns.jsonl
    try cwd.writeFile(io, .{
        .sub_path = paths.localhub_dir ++ "/memory/patterns.jsonl",
        .data = "",
    });

    try cli.print(io,
        \\[localhub] Initialized .localhub/ for {s}
        \\  Base branch: {s} (new issue branches start here)
        \\  Issues:      .localhub/issues/{{open,closed,blocked}}/
        \\  Reviews:     .localhub/reviews/{{active,done}}/
        \\  Memory:      .localhub/memory/patterns.jsonl
        \\
        \\
    , .{ repo_name, base_branch });

    // Install hooks, commands, CLAUDE.local.md, and exclude them from git
    try update_cmd.run(allocator, io, &.{});

    try cli.write(io, "\nNext steps:\n  lh issue create \"Your first issue\"\n  lh status\n");
}
