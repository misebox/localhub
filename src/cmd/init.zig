const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");
const update_cmd = @import("update.zig");

pub const usage =
    \\Usage: lh init [name] [--name <name>] [--dry-run]
    \\
    \\Set up localhub in this git repository. Run it at the repository root,
    \\on the branch that new issue branches should start from.
    \\
    \\Checks first; if one fails, nothing is written:
    \\  - the current directory is the root of a git repository
    \\  - neither it nor a parent directory has .localhub/ already
    \\  - HEAD is on a branch, not detached
    \\
    \\Then writes:
    \\  .localhub/config                   repository name and base_branch (the current
    \\                                     branch)
    \\  .localhub/memory/ tmp/ cache/ .gitignore
    \\                                     data; memory/patterns.jsonl starts empty
    \\  .localhub/hooks/check-deny.sh      PreToolUse hook: deny destructive Bash commands
    \\  .localhub/hooks/log-permission.sh  PermissionRequest hook: log permission prompts
    \\  .localhub/installed-files          hashes that let update/uninstall spot your edits
    \\  .claude/settings.local.json        registers the two hooks above, `lh track`
    \\                                     (PostToolUse on Write|Edit), `lh ask-watch`
    \\                                     (PostToolUse, UserPromptSubmit) and `lh flush`
    \\                                     (Stop), and allows Bash(lh:*). Other settings are kept
    \\  .claude/commands/lh-issue.md, lh-review.md, lh-status.md, lh-work.md
    \\                                     slash commands /lh-issue, /lh-review, ...
    \\  CLAUDE.local.md                    appends a "## localhub" section with the workflow
    \\  .git/info/exclude                  adds all of the above, so none of it is committed
    \\  ~/.config/localhub/config.json     registers the project, which `lh serve` shows
    \\                                     ($XDG_CONFIG_HOME/localhub/ if that is set)
    \\
    \\It does not commit, create or switch branches, change .gitignore or
    \\CLAUDE.md, or touch remotes.
    \\
    \\Options:
    \\  [name]         repository name shown by lh status (default: the directory name)
    \\  --name <name>  name of the project in lh serve and its URLs (default: the
    \\                 repository name); it must differ from the other projects'
    \\  --dry-run      run the checks and list what would be written, without writing
    \\
    \\Undo with `lh uninstall` (`lh uninstall --purge` also deletes .localhub/).
    \\
;

pub fn run(allocator: std.mem.Allocator, io: Io, environ: *const std.process.Environ.Map, args: []const [:0]const u8) !void {
    var dry_run = false;
    var name: ?[]const u8 = null;
    var project_name: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--dry-run")) {
            dry_run = true;
        } else if (std.mem.eql(u8, arg, "--name")) {
            i += 1;
            if (i == args.len) cli.fail(io, "--name needs a name (run `lh init --help`)", .{});
            project_name = args[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            cli.fail(io, "unknown option: {s} (run `lh init --help`)", .{arg});
        } else if (name == null) {
            name = arg;
        } else {
            cli.fail(io, "too many arguments (run `lh init --help`)", .{});
        }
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
    const repo_name: []const u8 = name orelse std.fs.path.basename(cwd_path);
    for (repo_name) |c| {
        if (std.ascii.isControl(c)) cli.fail(io, "the repository name must be a single line", .{});
    }

    // New issue branches start from the branch checked out now.
    const base_branch = try git.currentBranch(allocator, io) orelse
        cli.fail(io, "HEAD is detached: switch to the branch issues should start from, then run `lh init`", .{});
    defer allocator.free(base_branch);

    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const registering: update_cmd.Registering = try .prepare(arena, io, environ, project_name, repo_name);

    if (dry_run) {
        try cli.print(io,
            \\Checks passed. Dry run: nothing is written.
            \\  create     {s}/config (repository_name = {s}, base_branch = {s})
            \\  create     {s}/.gitignore, {s}/memory/patterns.jsonl
            \\
        , .{ paths.localhub_dir, repo_name, base_branch, paths.localhub_dir, paths.localhub_dir });
        try update_cmd.apply(allocator, io, true);
        return registering.finish(arena, io, true);
    }

    // Create directory structure (update also ensures dirs, but init needs them for config write)
    for (update_cmd.data_dirs) |dir| {
        try cwd.createDirPath(io, dir);
    }

    // Write config
    try config.write(io, paths.localhub_dir ++ "/config", .{
        .repository_name = repo_name,
        .version = @import("build_options").version,
        .base_branch = base_branch,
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
        \\  Data:        .localhub/lh.db
        \\  Memory:      .localhub/memory/patterns.jsonl
        \\
        \\
    , .{ repo_name, base_branch });

    // Install hooks, commands, CLAUDE.local.md, and exclude them from git
    try update_cmd.apply(allocator, io, false);
    try registering.finish(arena, io, false);

    try cli.write(io, "\nNext steps:\n  lh issue create \"Your first issue\"\n  lh issue start 1\n  lh status\n");
}
