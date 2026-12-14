const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");
const update_cmd = @import("update.zig");

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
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

    // Create directory structure (update also ensures dirs, but init needs them for config write)
    for (update_cmd.data_dirs) |dir| {
        try cwd.createDirPath(io, dir);
    }

    // Write config
    try config.write(io, paths.localhub_dir ++ "/config", .{
        .repository_name = repo_name,
        .version = "0.1.0",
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

    // Initialize bare repo
    var bare_result = try git.run(allocator, io, &.{ "init", "--bare", paths.localhub_dir ++ "/local.git" });
    defer bare_result.deinit(allocator);
    if (!bare_result.success()) {
        cli.fail(io, "failed to create bare repo", .{});
    }

    // Add remote "local"
    var remote_result = try git.run(allocator, io, &.{ "remote", "add", "local", paths.localhub_dir ++ "/local.git" });
    defer remote_result.deinit(allocator);

    // Push current branch to local
    var push_result = try git.run(allocator, io, &.{ "push", "local", "HEAD" });
    defer push_result.deinit(allocator);

    try cli.print(io,
        \\[localhub] Initialized .localhub/ for {s}
        \\  Bare repo: .localhub/local.git/ (remote "local")
        \\  Issues:    .localhub/issues/{{open,closed,blocked}}/
        \\  Reviews:   .localhub/reviews/{{active,done}}/
        \\  Memory:    .localhub/memory/patterns.jsonl
        \\
        \\
    , .{repo_name});

    // Install hooks, commands, CLAUDE.local.md, and exclude them from git
    try update_cmd.run(allocator, io, &.{});

    try cli.write(io, "\nNext steps:\n  lh issue create \"Your first issue\"\n  lh status\n");
}
