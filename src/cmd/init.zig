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
    \\
    \\Then writes:
    \\  .localhub/config                repository name; base_branch is left empty, which
    \\                                  means main or master, whichever exists
    \\  .localhub/memory/ tmp/ cache/   data; memory/patterns.jsonl starts empty
    \\  .localhub/templates/proposal.md the default template for proposals, yours to
    \\                                  change (`lh template --help`)
    \\  .localhub/.gitignore            "*", so .localhub/ keeps itself out of git
    \\  ~/.config/localhub/config.json  registers the project, which `lh serve` shows
    \\                                  ($XDG_CONFIG_HOME/localhub/ if that is set)
    \\
    \\It writes nothing else in the repository: not .gitignore, .git/info/exclude,
    \\the git config or .claude/. It does not commit, create or switch branches, or
    \\touch remotes. `lh claude install` adds the skills and hooks for Claude Code.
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

    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const base_branch = for ([_][]const u8{ "main", "master" }) |candidate| {
        if (try git.branchExists(arena, io, candidate)) break candidate;
    } else "none yet: set one with `lh config set base_branch <branch>`";
    const registering: update_cmd.Registering = try .prepare(arena, io, environ, project_name, repo_name);

    if (dry_run) {
        try cli.print(io,
            \\Checks passed. Dry run: nothing is written.
            \\  create     {s}/config (repository_name = {s})
            \\  create     {s}/memory/patterns.jsonl
            \\
        , .{ paths.localhub_dir, repo_name, paths.localhub_dir });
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
        .base_branch = "",
    });

    try cwd.writeFile(io, .{ .sub_path = update_cmd.gitignore_path, .data = update_cmd.gitignore });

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

    try update_cmd.apply(allocator, io, false);
    try registering.finish(arena, io, false);

    try cli.write(io,
        \\
        \\Set these up first; the rest of the work goes smoother:
        \\  lh policy set <text>          the rules for all work in the project
        \\  lh template set proposal <text>
        \\                                the template that proposals start from
        \\  lh memory add <pattern>       what to remember, such as a pitfall
        \\  lh command add <name> <line>  commands such as the tests
        \\  lh trigger add <name> ...     run commands on proposals and merges
        \\  lh issue edit <id> --add-label <name>
        \\                                labels to group issues
        \\  lh config set <key> <value>   settings such as base_branch
        \\
        \\Next steps:
        \\  lh issue create "Your first issue"
        \\  lh issue start 1
        \\  lh status
        \\
    );
    try update_cmd.hintClaude(arena, io, environ);
}
