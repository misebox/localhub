const std = @import("std");
const app = @import("lib/app.zig");
const cli = @import("lib/cli.zig");
const files = @import("lib/files.zig");
const paths = @import("lib/paths.zig");
const init_cmd = @import("cmd/init.zig");
const issue_cmd = @import("cmd/issue.zig");
const item_cmd = @import("cmd/item.zig");
const attach_cmd = @import("cmd/attach.zig");
const proposal_cmd = @import("cmd/proposal.zig");
const memory_cmd = @import("cmd/memory.zig");
const policy_cmd = @import("cmd/policy.zig");
const status_cmd = @import("cmd/status.zig");
const settings_cmd = @import("cmd/settings.zig");
const generate_cmd = @import("cmd/generate.zig");
const track_cmd = @import("cmd/track.zig");
const flush_cmd = @import("cmd/flush.zig");
const update_cmd = @import("cmd/update.zig");
const safe_rm_cmd = @import("cmd/safe_rm.zig");
const check_deny_cmd = @import("cmd/check_deny.zig");
const uninstall_cmd = @import("cmd/uninstall.zig");
const log_permission_cmd = @import("cmd/log_permission.zig");
const config_cmd = @import("cmd/config.zig");
const guide_cmd = @import("cmd/guide.zig");
const ask_watch_cmd = @import("cmd/ask_watch.zig");
const session_start_cmd = @import("cmd/session_start.zig");
const install_claude_cmd = @import("cmd/install_claude.zig");
const hook = @import("lib/hook.zig");
const wait_cmd = @import("cmd/wait.zig");
const serve_cmd = @import("cmd/serve.zig");
const command_cmd = @import("cmd/command.zig");
const run_cmd = @import("cmd/run.zig");
const trigger_cmd = @import("cmd/trigger.zig");
const label_cmd = @import("cmd/label.zig");

pub const version = @import("build_options").version;

const Command = enum {
    init,
    update,
    uninstall,
    @"install-claude",
    @"uninstall-claude",
    issue,
    proposal,
    pr,
    show,
    edit,
    comment,
    reply,
    delete,
    history,
    resolve,
    unresolve,
    react,
    ask,
    wait,
    attach,
    close,
    reopen,
    memory,
    policy,
    command,
    run,
    trigger,
    label,
    status,
    settings,
    serve,
    config,
    generate,
    track,
    flush,
    @"safe-rm",
    @"check-deny",
    @"log-permission",
    @"ask-watch",
    @"session-start",
    @"run-job",
    guide,
    help,
    version,
};

const usage =
    \\lh -- issues, proposals and notes for one git repository, kept in .localhub/
    \\
    \\Usage: lh [--root <path>] <command> [args]
    \\
    \\  --root <path>  Work on the project in that folder, which has .localhub/
    \\                 itself (`lh --root <path> init` sets one up there); lh and
    \\                 git run in it. Without it, lh looks for .localhub/ in the
    \\                 current folder and its parents.
    \\
    \\Typical flow:
    \\  lh issue create "Add login"     write down a task (no branch yet)
    \\  lh issue start 1                create its branch and switch to it
    \\  ... edit and commit ...
    \\  lh pr create                    propose to merge the branch
    \\  lh pr approve 2
    \\  lh pr merge 2                   merge it and close the issue
    \\
    \\Issues and proposals share their numbers:
    \\  issue      create, import, start, link, depends, relate, unrelate, block,
    \\             unblock, list
    \\  proposal   create, list, ready, draft, diff, approve, request-changes, update,
    \\             merge, link, unlink (short: pr)
    \\  show       Show one with its comments, commits and events
    \\  edit       Change a title or a text you wrote
    \\  comment    Add a comment, to a line of a proposal with --at
    \\  reply      Reply to a comment, such as 2.1
    \\  resolve    Mark comments as handled (unresolve: open them again)
    \\  react      Answer with a reaction: ok, not-sure, explain, what, done
    \\  ask        Ask an agent to look at one
    \\  wait       Wait until an agent is asked to look
    \\  attach     Attach files
    \\  close      Close one (reopen: open it again)
    \\  delete     Delete an issue, a proposal or a comment you wrote
    \\  history    Show the texts before each edit
    \\
    \\Daily work:
    \\  status     Base branch, current branch, issues, proposals and patterns
    \\  settings   Every setting at once: policy, memory, commands, triggers,
    \\             labels and config
    \\  policy     Show or replace the rules for all work in the project
    \\  memory     add, edit, search, list, forget learned patterns
    \\  command    list, show, add, edit, remove commands such as tests and builds
    \\  run        Run a command here; list, show and cancel runs
    \\  trigger    list, show, add, edit, require, remove triggers that run commands on events
    \\  label      list, rename, color, delete the labels of issues
    \\  serve      Show issues and proposals in the browser, always current
    \\
    \\Setup:
    \\  init       Set up lh in this repository (`lh init --help` lists every file)
    \\  config     Show or change settings such as base_branch (get, set)
    \\  update     Bring .localhub/ up to date after upgrading lh
    \\  uninstall  Remove what init and update set up (--purge: .localhub/ too)
    \\  install-claude    Add lh's skills and hooks to Claude Code (--global: for
    \\                    all projects)
    \\  uninstall-claude  Remove them
    \\
    \\Run by Claude Code hooks, not by hand. Outside a localhub project they do nothing:
    \\  session-start   Tell a session how to use lh, and the policy
    \\  track           Record an edited file path
    \\  flush           Record the edited files on the current branch's issue
    \\  check-deny      Deny destructive Bash commands
    \\  log-permission  Log permission prompts
    \\  ask-watch       Tell a session that an agent is asked to look
    \\
    \\Run by lh, not by hand:
    \\  run-job         Run a job of commands in the background
    \\
    \\Other:
    \\  safe-rm    Delete files inside the current directory or /tmp
    \\  generate   Print the hook settings and the skills
    \\  guide      How to use lh, task by task (`lh guide <topic>` for one)
    \\  help       This help (`lh help <command>` for one command)
    \\  version    Show the version (also --version)
    \\
    \\New to lh: lh guide.  Every option of a command: lh <command> --help
    \\
;

fn commandUsage(cmd: Command) []const u8 {
    return switch (cmd) {
        .init => init_cmd.usage,
        .update =>
        \\Usage: lh update [--name <name>] [--dry-run]
        \\
        \\Bring .localhub/ up to date, and register the project in the global config
        \\(~/.config/localhub/config.json), which `lh serve` shows all registered
        \\projects from. Writes nothing outside .localhub/ but what it cleans up:
        \\  - issues and reviews that an older lh kept in files go to the database;
        \\    the files go to .localhub/backup/
        \\  - what an older lh wrote is removed unless you edited it: the slash
        \\    commands in .claude/commands/, .localhub/hooks/ and the hooks that ran
        \\    it, the "## localhub" section of CLAUDE.local.md, and its lines in
        \\    .git/info/exclude (each kept while a file it covers is left)
        \\  - worktrees in .lh-worktrees/ move to .localhub/worktrees/, except those
        \\    a run uses, which the next update moves
        \\  --name <name>  Name of the project in lh serve and its URLs (default: the
        \\                 registered name, else the repository name)
        \\  --dry-run      Show what would change without writing anything
        \\
        ,
        .uninstall =>
        \\Usage: lh uninstall [--dry-run] [--purge]
        \\
        \\Remove the project's registration in the global config, and what an
        \\older lh wrote outside .localhub/, as `lh update` does. Files you edited
        \\are kept. `lh uninstall-claude` removes the skills and hooks.
        \\  --dry-run  Show what would change without changing anything
        \\  --purge    Also delete .localhub/ (issues, proposals, memory)
        \\
        ,
        .status =>
        \\Usage: lh status [--json | --web [--no-open]]
        \\
        \\Show the base branch, current branch, and issues, proposals and patterns.
        \\  --json     The numbers as {"repositoryName", "baseBranch", "branch",
        \\             "issues": {"open", "blocked", "closed"}, "proposals": {"open",
        \\             "draft", "closed", "merged"}, "patterns"}
        \\  --web      Open the overview page of the running `lh serve`
        \\  --no-open  With --web: print its URL only
        \\
        ,
        .track =>
        \\Usage: lh track [<file>]
        \\
        \\PostToolUse hook: record an edited file path. Without <file>, read the
        \\hook JSON from stdin.
        \\
        ,
        .flush =>
        \\Usage: lh flush
        \\
        \\Stop hook: record the edited files on the current branch's issue.
        \\
        ,
        .@"check-deny" =>
        \\Usage: lh check-deny
        \\
        \\PreToolUse hook: read the hook JSON from stdin and deny destructive Bash
        \\commands. See README "Denied commands".
        \\
        ,
        .@"log-permission" =>
        \\Usage: lh log-permission
        \\
        \\PermissionRequest hook: read the hook JSON from stdin and append one line
        \\to .localhub/permission.log, such as
        \\  2026-12-14T13:05:09 Bash(git:*) | git push origin main
        \\Commands are cut to 200 characters; the log keeps its newest part when it
        \\passes 256 KiB. Outside a localhub project it does nothing.
        \\
        ,
        .issue => issue_cmd.usage,
        .config => config_cmd.usage,
        .guide => guide_cmd.usage,
        .@"ask-watch" => ask_watch_cmd.usage,
        .@"session-start" => session_start_cmd.usage,
        .@"install-claude" => install_claude_cmd.usage,
        .@"uninstall-claude" => install_claude_cmd.uninstall_usage,
        .wait => wait_cmd.usage,
        .serve => serve_cmd.usage,
        .proposal, .pr => proposal_cmd.usage,
        .attach => attach_cmd.usage,
        .show, .edit, .comment, .reply, .delete, .history, .resolve, .unresolve, .react, .ask, .close, .reopen => unreachable, // writeUsage
        .memory => memory_cmd.usage,
        .policy => policy_cmd.usage,
        .command => command_cmd.usage,
        .run => run_cmd.usage,
        .trigger => trigger_cmd.usage,
        .label => label_cmd.usage,
        .settings => settings_cmd.usage,
        .@"run-job" =>
        \\Usage: lh run-job <id>
        \\
        \\Run a job of commands: what lh starts in the background for the pages and
        \\the triggers.
        \\
        ,
        .generate => generate_cmd.usage,
        .@"safe-rm" => safe_rm_cmd.usage,
        .help, .version => usage,
    };
}

fn writeUsage(io: std.Io, cmd: Command) !void {
    if (itemCommand(cmd)) |item| return item_cmd.writeUsage(io, item);
    try cli.write(io, commandUsage(cmd));
}

fn itemCommand(cmd: Command) ?item_cmd.Command {
    return std.meta.stringToEnum(item_cmd.Command, @tagName(cmd));
}

fn isHelpFlag(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const all_args = try init.minimal.args.toSlice(init.arena.allocator());
    // `lh --root <path> <command> ...`: the project to work on.
    var root: ?[]const u8 = null;
    var args = all_args;
    if (all_args.len > 1 and std.mem.eql(u8, all_args[1], "--root")) {
        if (all_args.len < 3) cli.fail(io, "--root needs a path (run `lh help`)", .{});
        root = all_args[2];
        args = try std.mem.concat(init.arena.allocator(), [:0]const u8, &.{ all_args[0..1], all_args[3..] });
    }

    if (args.len < 2 or isHelpFlag(args[1])) {
        try cli.write(io, usage);
        return;
    }

    const name = if (std.mem.eql(u8, args[1], "--version")) "version" else args[1];
    const cmd = std.meta.stringToEnum(Command, name) orelse
        cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[1]});

    // --help anywhere shows the command's help instead of running it, so `lh init --help` cannot init.
    for (args[2..]) |arg| {
        if (isHelpFlag(arg)) return writeUsage(io, cmd);
    }
    if (cmd == .help and args.len > 2) {
        const target = std.meta.stringToEnum(Command, args[2]) orelse
            cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[2]});
        return writeUsage(io, target);
    }

    paths.invocation_dir = try std.process.currentPathAlloc(io, init.arena.allocator());
    paths.git_dir = paths.invocation_dir;
    if (root) |path| {
        const absolute = try paths.fromInvocation(init.arena.allocator(), path);
        paths.enter(io, absolute) catch |err| cli.fail(io, "--root {s}: {t}", .{ path, err });
        if (cmd != .init and !files.exists(io, paths.localhub_dir)) {
            cli.fail(io, "--root {s}: not a localhub project (it has no {s}/)", .{ path, paths.localhub_dir });
        }
        return dispatchOrFail(init, cmd, args);
    }

    switch (cmd) {
        .init, .serve, .generate, .@"safe-rm", .guide, .help, .version => {},
        // In a project for it, anywhere with --global.
        .@"install-claude", .@"uninstall-claude" => _ = try paths.enterProjectRoot(gpa, io),
        .track, .flush, .@"check-deny", .@"log-permission", .@"ask-watch", .@"session-start" => return runHook(init, cmd, args[2..], true),
        else => {
            if (!try paths.enterProjectRoot(gpa, io)) {
                cli.fail(io, "not a localhub project (run `lh init` first)", .{});
            }
        },
    }
    return dispatchOrFail(init, cmd, args);
}

fn dispatchOrFail(init: std.process.Init, cmd: Command, args: []const [:0]const u8) !void {
    dispatch(init, cmd, args[2..]) catch |err| {
        // Like a program stopped by SIGPIPE: quiet, with status 128 + 13.
        if (err == error.WriteFailed and cli.isStdoutClosed()) std.process.exit(141);
        cli.fail(init.io, "{s} failed: {s}", .{ args[1], @errorName(err) });
    };
}

/// Runs a hook on the hook JSON from stdin. With `find_project`, in the project
/// found from the input's cwd, and not at all outside one. Errors are ignored,
/// so a hook never blocks Claude Code; check-deny denies on its own errors.
fn runHook(init: std.process.Init, cmd: Command, sub_args: []const [:0]const u8, find_project: bool) void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const has_file_arg = cmd == .track and sub_args.len > 0;
    const input = if (has_file_arg) "" else hook.readInput(arena, io);
    if (find_project and !(hook.enterProject(arena, io, input) catch false)) return;
    switch (cmd) {
        .track => track_cmd.run(arena, io, sub_args, input),
        .flush => flush_cmd.run(gpa, io),
        .@"check-deny" => check_deny_cmd.run(arena, io, input) catch {},
        .@"log-permission" => log_permission_cmd.run(arena, io, input),
        .@"ask-watch" => ask_watch_cmd.run(gpa, arena, io, input),
        .@"session-start" => session_start_cmd.run(arena, io),
        else => unreachable,
    }
}

fn dispatch(init: std.process.Init, cmd: Command, sub_args: []const [:0]const u8) !void {
    const gpa = init.gpa;
    const io = init.io;
    switch (cmd) {
        .init => try init_cmd.run(gpa, io, init.environ_map, sub_args),
        .update => try update_cmd.run(gpa, io, init.environ_map, sub_args),
        .uninstall => try uninstall_cmd.run(gpa, io, init.environ_map, sub_args),
        .@"install-claude" => try install_claude_cmd.install(init.arena.allocator(), io, init.environ_map, sub_args, files.exists(io, paths.localhub_dir)),
        .@"uninstall-claude" => try install_claude_cmd.uninstall(init.arena.allocator(), io, init.environ_map, sub_args, files.exists(io, paths.localhub_dir)),
        .issue => try app.run(init, sub_args, issue_cmd.run),
        .proposal, .pr => try app.run(init, sub_args, proposal_cmd.run),
        .attach => try app.run(init, sub_args, attach_cmd.run),
        .wait => try app.run(init, sub_args, wait_cmd.run),
        inline .show, .edit, .comment, .reply, .delete, .history, .resolve, .unresolve, .react, .ask, .close, .reopen => |tag| {
            try app.run(init, sub_args, item_cmd.runFor(@field(item_cmd.Command, @tagName(tag))));
        },
        .memory => try memory_cmd.run(gpa, io, sub_args),
        .policy => try app.run(init, sub_args, policy_cmd.run),
        .command => try app.run(init, sub_args, command_cmd.run),
        .run => try app.run(init, sub_args, run_cmd.run),
        .trigger => try app.run(init, sub_args, trigger_cmd.run),
        .label => try app.run(init, sub_args, label_cmd.run),
        .@"run-job" => try app.run(init, sub_args, run_cmd.runJob),
        .status => try app.run(init, sub_args, status_cmd.run),
        .settings => try app.run(init, sub_args, settings_cmd.run),
        .serve => try serve_cmd.run(init, sub_args),
        .config => try config_cmd.run(gpa, io, sub_args),
        .guide => try guide_cmd.run(io, sub_args),
        .generate => try generate_cmd.run(io, sub_args),
        .track, .flush, .@"check-deny", .@"log-permission", .@"ask-watch", .@"session-start" => runHook(init, cmd, sub_args, false),
        .@"safe-rm" => try safe_rm_cmd.run(gpa, io, sub_args),
        .help => try cli.write(io, usage),
        .version => try cli.write(io, "lh " ++ version ++ "\n"),
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("lib/exclude.zig");
    _ = @import("lib/date.zig");
    _ = @import("lib/slots.zig");
    _ = @import("lib/db.zig");
    _ = @import("api/lists.zig");
    _ = @import("api/query.zig");
    _ = @import("api/router.zig");
    _ = @import("cmd/issue.zig");
    _ = @import("cmd/item.zig");
    _ = @import("cmd/proposal.zig");
    _ = @import("cmd/attach.zig");
    _ = @import("lib/args.zig");
    _ = @import("lib/branches.zig");
    _ = @import("lib/media_types.zig");
    _ = @import("lib/migrate.zig");
    _ = @import("lib/migrate/issues.zig");
    _ = @import("lib/migrate/reviews.zig");
    _ = @import("lib/diff.zig");
    _ = @import("lib/commits.zig");
    _ = @import("lib/creating.zig");
    _ = @import("lib/patterns.zig");
    _ = @import("lib/conflicts.zig");
    _ = @import("lib/highlight.zig");
    _ = @import("lib/json.zig");
    _ = @import("lib/markdown.zig");
    _ = @import("lib/web.zig");
    _ = @import("lib/global_config.zig");
    _ = @import("lib/app.zig");
    _ = @import("lib/sessions.zig");
    _ = @import("cmd/serve.zig");
    _ = @import("lib/refs.zig");
    _ = @import("lib/self_update.zig");
    _ = @import("lib/disk_usage.zig");
    _ = @import("cmd/memory.zig");
    _ = @import("cmd/flush.zig");
    _ = @import("cmd/safe_rm.zig");
    _ = @import("cmd/check_deny.zig");
    _ = @import("cmd/uninstall.zig");
    _ = @import("cmd/log_permission.zig");
    _ = @import("cmd/update.zig");
    _ = @import("cmd/config.zig");
    _ = @import("cmd/guide.zig");
    _ = @import("cmd/session_start.zig");
    _ = @import("lib/hook.zig");
    _ = @import("lib/claude.zig");
    _ = @import("cmd/legacy.zig");
    _ = @import("cmd/install_claude.zig");
    _ = @import("lib/running.zig");
    _ = @import("lib/db/commands.zig");
    _ = @import("lib/glob.zig");
    _ = @import("lib/triggering.zig");
    _ = @import("lib/db/triggers.zig");
    _ = @import("lib/watch.zig");
}
