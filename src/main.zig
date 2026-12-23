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
const template_cmd = @import("cmd/template.zig");
const desk_cmd = @import("cmd/desk.zig");
const status_cmd = @import("cmd/status.zig");
const sync_cmd = @import("cmd/sync.zig");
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
    issue,
    proposal,
    pr,
    comment,
    agent,
    attach,
    memory,
    policy,
    template,
    desk,
    command,
    run,
    trigger,
    label,
    status,
    sync,
    settings,
    serve,
    config,
    claude,
    hook,
    guide,
    help,
    version,
    // The older short forms of what `lh issue` and `lh pr` share, for both kinds.
    show,
    edit,
    close,
    reopen,
    delete,
    history,
};

const Agent = enum { ask, wait };
const Claude = enum { install, uninstall };
const Hook = enum { @"session-start", track, flush, @"check-deny", @"log-permission", @"ask-watch", @"run-job", generate, @"safe-rm" };

/// Older forms and the commands they stand for: `lh reply 2.1 ok` runs
/// `lh comment reply 2.1 ok`, and each hook name `lh hook <name>`.
const aliases = [_]struct { []const u8, [2][:0]const u8 }{
    .{ "install-claude", .{ "claude", "install" } },
    .{ "uninstall-claude", .{ "claude", "uninstall" } },
    .{ "reply", .{ "comment", "reply" } },
    .{ "resolve", .{ "comment", "resolve" } },
    .{ "unresolve", .{ "comment", "unresolve" } },
    .{ "react", .{ "comment", "react" } },
    .{ "ask", .{ "agent", "ask" } },
    .{ "wait", .{ "agent", "wait" } },
};

/// `args` with the older form at `at` replaced by the command it stands for.
fn expandAlias(arena: std.mem.Allocator, args: []const [:0]const u8, at: usize) ![]const [:0]const u8 {
    if (args.len <= at) return args;
    const name = args[at];
    const new: [2][:0]const u8 = if (std.meta.stringToEnum(Hook, name) != null) .{ "hook", name } else for (aliases) |alias| {
        if (std.mem.eql(u8, alias[0], name)) break alias[1];
    } else return args;
    return std.mem.concat(arena, [:0]const u8, &.{ args[0..at], &new, args[at + 1 ..] });
}

test expandAlias {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const [:0]const u8, []const [:0]const u8 }{
        .{ &.{ "lh", "track", "a" }, &.{ "lh", "hook", "track", "a" } },
        .{ &.{ "lh", "install-claude", "--global" }, &.{ "lh", "claude", "install", "--global" } },
        .{ &.{ "lh", "help", "reply" }, &.{ "lh", "help", "reply" } },
        .{ &.{ "lh", "show", "3" }, &.{ "lh", "show", "3" } },
    };
    for (cases) |case| {
        const got = try expandAlias(arena.allocator(), case[0], 1);
        try std.testing.expectEqual(case[1].len, got.len);
        for (case[1], got) |want, arg| try std.testing.expectEqualStrings(want, arg);
    }
}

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
    \\  issue      create list show edit close reopen delete history
    \\             start link unlink block unblock import
    \\  pr         create list show edit close reopen delete history
    \\             diff ready draft approve request-changes withdraw check
    \\             update merge publish link unlink (also: proposal)
    \\  comment    add reply edit delete resolve unresolve react
    \\             (`lh comment <id> <text>` adds one)
    \\  agent      ask: ask an agent to look at one; wait: until one is asked
    \\  attach     Attach files
    \\
    \\Daily work:
    \\  status     Base branch, current branch, issues, proposals, patterns and
    \\             the size of the worktrees and the cache
    \\  settings   Every setting at once: policy, memory, commands, triggers,
    \\             labels and config
    \\  policy     Show or replace the rules for all work in the project
    \\  template   Show or replace the template that new proposals start from
    \\  memory     add, edit, search, list, forget learned patterns
    \\  desk       Files of the project that are not committed: list, show, add,
    \\             edit, mkdir, mv, delete, search
    \\  command    list, show, add, edit, remove commands such as tests and builds
    \\  run        Run a command here; list, show and cancel runs; clean
    \\             the run worktrees
    \\  trigger    list, show, add, edit, require, remove triggers that run commands on events
    \\  label      list, rename, color, delete the labels of issues
    \\  serve      Show issues and proposals in the browser, always current
    \\  sync       Close the published proposals that were merged or closed on
    \\             GitHub, and the issues they finish
    \\
    \\Setup:
    \\  init       Set up lh in this repository (`lh init --help` lists every file)
    \\  config     Show or change settings such as base_branch (get, set)
    \\  update     Bring .localhub/ up to date after upgrading lh
    \\  uninstall  Remove what init and update set up (--purge: .localhub/ too)
    \\  claude     install: add lh's skills and hooks to Claude Code (--global: for
    \\             all projects); uninstall: remove them
    \\  hook       session-start track flush check-deny log-permission ask-watch
    \\             run-job generate safe-rm: what Claude Code hooks and lh run
    \\
    \\Other:
    \\  guide      How to use lh, task by task (`lh guide <topic>` for one)
    \\  help       This help (`lh help <command> [<verb>]` for one command)
    \\  version    Show the version (also --version)
    \\
    \\The older short forms still work, such as lh show, lh reply, lh ask,
    \\lh install-claude and lh session-start.
    \\
    \\New to lh: lh guide.  Every option of a command: lh <command> [<verb>] --help
    \\
;

const agent_usage =
    \\Usage: lh agent <verb> [args]
    \\
    \\  ask <id> [<note>] | <id> --cancel
    \\                 Ask an agent to look at an issue or a proposal
    \\  wait [<id>...] Wait until someone asks an agent to look
    \\
    \\Each verb: lh agent <verb> --help
    \\
;

const hook_usage =
    \\Usage: lh hook <name> [args]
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
    \\  generate        Print the hook settings and the skills
    \\  safe-rm         Delete files inside the current directory or /tmp
    \\
    \\Each one: lh hook <name> --help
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
        \\are kept. `lh claude uninstall` removes the skills and hooks.
        \\  --dry-run  Show what would change without changing anything
        \\  --purge    Also delete .localhub/ (issues, proposals, memory)
        \\
        ,
        .status =>
        \\Usage: lh status [--json | --web [--no-open]]
        \\
        \\Show the base branch, current branch, issues, proposals and patterns, and
        \\the size of .localhub/worktrees/ and .localhub/cache/ (`lh run clean`
        \\makes them smaller).
        \\  --json     The numbers as {"repositoryName", "baseBranch", "branch",
        \\             "issues": {"open", "blocked", "closed"}, "proposals": {"open",
        \\             "draft", "closed", "merged"}, "patterns", "worktreeBytes",
        \\             "cacheBytes"}
        \\  --web      Open the overview page of the running `lh serve`
        \\  --no-open  With --web: print its URL only
        \\
        ,
        .issue => issue_cmd.usage,
        .config => config_cmd.usage,
        .guide => guide_cmd.usage,
        .serve => serve_cmd.usage,
        .sync => sync_cmd.usage,
        .proposal, .pr => proposal_cmd.usage,
        .comment => item_cmd.comment_usage,
        .agent => agent_usage,
        .claude => install_claude_cmd.usage ++ "\n" ++ install_claude_cmd.uninstall_usage,
        .hook => hook_usage,
        .attach => attach_cmd.usage,
        .show, .edit, .close, .reopen, .delete, .history => unreachable, // writeUsage
        .memory => memory_cmd.usage,
        .policy => policy_cmd.usage,
        .template => template_cmd.usage,
        .desk => desk_cmd.usage,
        .command => command_cmd.usage,
        .run => run_cmd.usage,
        .trigger => trigger_cmd.usage,
        .label => label_cmd.usage,
        .settings => settings_cmd.usage,
        .help, .version => usage,
    };
}

fn hookUsage(name: Hook) []const u8 {
    return switch (name) {
        .track =>
        \\Usage: lh hook track [<file>]
        \\
        \\PostToolUse hook: record an edited file path. Without <file>, read the
        \\hook JSON from stdin.
        \\
        ,
        .flush =>
        \\Usage: lh hook flush
        \\
        \\Stop hook: record the edited files on the current branch's issue.
        \\
        ,
        .@"check-deny" =>
        \\Usage: lh hook check-deny
        \\
        \\PreToolUse hook: read the hook JSON from stdin and deny destructive Bash
        \\commands. See README "Denied commands".
        \\
        ,
        .@"log-permission" =>
        \\Usage: lh hook log-permission
        \\
        \\PermissionRequest hook: read the hook JSON from stdin and append one line
        \\to .localhub/permission.log, such as
        \\  2026-12-14T13:05:09 Bash(git:*) | git push origin main
        \\Commands are cut to 200 characters; the log keeps its newest part when it
        \\passes 256 KiB. Outside a localhub project it does nothing.
        \\
        ,
        .@"ask-watch" => ask_watch_cmd.usage,
        .@"session-start" => session_start_cmd.usage,
        .@"run-job" =>
        \\Usage: lh hook run-job <id>
        \\
        \\Run a job of commands: what lh starts in the background for the pages and
        \\the triggers.
        \\
        ,
        .generate => generate_cmd.usage,
        .@"safe-rm" => safe_rm_cmd.usage,
    };
}

/// The help of a command, or of its verb `sub` where that has one of its own.
fn writeUsage(io: std.Io, cmd: Command, sub: ?[]const u8) !void {
    const verb = sub orelse "";
    switch (cmd) {
        .issue, .proposal, .pr => if (item_cmd.sharedCommand(verb)) |item| {
            return item_cmd.writeUsage(io, item, if (cmd == .issue) .issue else .proposal);
        },
        .comment => if (item_cmd.commentCommand(verb)) |item| return item_cmd.writeUsage(io, item, .comment),
        .agent => if (std.meta.stringToEnum(Agent, verb)) |agent| return switch (agent) {
            .ask => item_cmd.writeUsage(io, .ask, .agent),
            .wait => cli.write(io, wait_cmd.usage),
        },
        .claude => if (std.meta.stringToEnum(Claude, verb)) |claude| return cli.write(io, switch (claude) {
            .install => install_claude_cmd.usage,
            .uninstall => install_claude_cmd.uninstall_usage,
        }),
        .hook => if (std.meta.stringToEnum(Hook, verb)) |name| return cli.write(io, hookUsage(name)),
        inline .show, .edit, .close, .reopen, .delete, .history => |tag| {
            return item_cmd.writeUsage(io, @field(item_cmd.Command, @tagName(tag)), .none);
        },
        else => {},
    }
    try cli.write(io, commandUsage(cmd));
}

/// The verb of `lh <group> <verb>`, such as `install` of `lh claude install`.
fn verbOf(comptime E: type, io: std.Io, group: Command, sub_args: []const [:0]const u8) E {
    return std.meta.stringToEnum(E, sub_args[0]) orelse
        cli.fail(io, "unknown {t} verb: {s} (run `lh help {t}`)", .{ group, sub_args[0], group });
}

fn isHelpFlag(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const all_args = try init.minimal.args.toSlice(arena);
    // `lh --root <path> <command> ...`: the project to work on.
    var root: ?[]const u8 = null;
    var args: []const [:0]const u8 = all_args;
    if (all_args.len > 1 and std.mem.eql(u8, all_args[1], "--root")) {
        if (all_args.len < 3) cli.fail(io, "--root needs a path (run `lh help`)", .{});
        root = all_args[2];
        args = try std.mem.concat(arena, [:0]const u8, &.{ all_args[0..1], all_args[3..] });
    }

    if (args.len < 2 or isHelpFlag(args[1])) {
        try cli.write(io, usage);
        return;
    }

    args = try expandAlias(arena, args, 1);
    const name = if (std.mem.eql(u8, args[1], "--version")) "version" else args[1];
    const cmd = std.meta.stringToEnum(Command, name) orelse
        cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[1]});

    // --help anywhere shows the command's help instead of running it, so `lh init --help` cannot init.
    for (args[2..]) |arg| {
        if (isHelpFlag(arg)) return writeUsage(io, cmd, if (isHelpFlag(args[2])) null else args[2]);
    }
    if (cmd == .help and args.len > 2) {
        const help_args = try expandAlias(arena, args, 2);
        const target = std.meta.stringToEnum(Command, help_args[2]) orelse
            cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[2]});
        return writeUsage(io, target, if (help_args.len > 3) help_args[3] else null);
    }
    // These need a verb: alone, they show what they have.
    switch (cmd) {
        .comment, .agent, .claude, .hook => if (args.len == 2) return writeUsage(io, cmd, null),
        else => {},
    }

    paths.invocation_dir = try std.process.currentPathAlloc(io, arena);
    paths.git_dir = paths.invocation_dir;
    if (root) |path| {
        const absolute = try paths.fromInvocation(arena, path);
        paths.enter(io, absolute) catch |err| cli.fail(io, "--root {s}: {t}", .{ path, err });
        if (cmd != .init and !files.exists(io, paths.localhub_dir)) {
            cli.fail(io, "--root {s}: not a localhub project (it has no {s}/)", .{ path, paths.localhub_dir });
        }
        return dispatchOrFail(init, cmd, args);
    }

    switch (cmd) {
        .init, .serve, .guide, .help, .version => {},
        // In a project for it, anywhere with --global.
        .claude => _ = try paths.enterProjectRoot(gpa, io),
        .hook => switch (verbOf(Hook, io, cmd, args[2..])) {
            .generate, .@"safe-rm" => {},
            .@"run-job" => try enterProject(gpa, io),
            else => |hook_name| return runHook(init, hook_name, args[3..], true),
        },
        else => try enterProject(gpa, io),
    }
    return dispatchOrFail(init, cmd, args);
}

fn enterProject(gpa: std.mem.Allocator, io: std.Io) !void {
    if (!try paths.enterProjectRoot(gpa, io)) cli.fail(io, "not a localhub project (run `lh init` first)", .{});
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
fn runHook(init: std.process.Init, name: Hook, sub_args: []const [:0]const u8, find_project: bool) void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const has_file_arg = name == .track and sub_args.len > 0;
    const input = if (has_file_arg) "" else hook.readInput(arena, io);
    if (find_project and !(hook.enterProject(arena, io, input) catch false)) return;
    switch (name) {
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
        .claude => {
            const in_project = files.exists(io, paths.localhub_dir);
            const arena = init.arena.allocator();
            switch (verbOf(Claude, io, cmd, sub_args)) {
                .install => try install_claude_cmd.install(arena, io, init.environ_map, sub_args[1..], in_project),
                .uninstall => try install_claude_cmd.uninstall(arena, io, init.environ_map, sub_args[1..], in_project),
            }
        },
        .issue => try app.run(init, sub_args, issue_cmd.run),
        .proposal, .pr => try app.run(init, sub_args, proposal_cmd.run),
        .comment => try app.run(init, sub_args, item_cmd.runComment),
        .agent => try app.run(init, sub_args[1..], switch (verbOf(Agent, io, cmd, sub_args)) {
            .ask => item_cmd.runFor(.ask, .agent),
            .wait => &wait_cmd.run,
        }),
        .attach => try app.run(init, sub_args, attach_cmd.run),
        inline .show, .edit, .close, .reopen, .delete, .history => |tag| {
            try app.run(init, sub_args, item_cmd.runFor(@field(item_cmd.Command, @tagName(tag)), .none));
        },
        .memory => try memory_cmd.run(gpa, io, sub_args),
        .policy => try app.run(init, sub_args, policy_cmd.run),
        .template => try app.run(init, sub_args, template_cmd.run),
        .desk => try app.run(init, sub_args, desk_cmd.run),
        .command => try app.run(init, sub_args, command_cmd.run),
        .run => try app.run(init, sub_args, run_cmd.run),
        .trigger => try app.run(init, sub_args, trigger_cmd.run),
        .label => try app.run(init, sub_args, label_cmd.run),
        .status => try app.run(init, sub_args, status_cmd.run),
        .sync => try app.run(init, sub_args, sync_cmd.run),
        .settings => try app.run(init, sub_args, settings_cmd.run),
        .serve => try serve_cmd.run(init, sub_args),
        .config => try config_cmd.run(gpa, io, sub_args),
        .guide => try guide_cmd.run(io, sub_args),
        .hook => switch (verbOf(Hook, io, cmd, sub_args)) {
            .generate => try generate_cmd.run(io, sub_args[1..]),
            .@"safe-rm" => try safe_rm_cmd.run(gpa, io, sub_args[1..]),
            .@"run-job" => try app.run(init, sub_args[1..], run_cmd.runJob),
            else => |name| runHook(init, name, sub_args[1..], false),
        },
        .help => try cli.write(io, usage),
        .version => try cli.write(io, "lh " ++ version ++ "\n"),
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("lib/exclude.zig");
    _ = @import("lib/date.zig");
    _ = @import("lib/activity.zig");
    _ = @import("lib/slots.zig");
    _ = @import("lib/db.zig");
    _ = @import("api/diffs.zig");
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
    _ = @import("lib/github.zig");
    _ = @import("lib/commits.zig");
    _ = @import("lib/creating.zig");
    _ = @import("lib/patterns.zig");
    _ = @import("lib/templates.zig");
    _ = @import("lib/desk.zig");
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
    _ = @import("lib/cleaning.zig");
    _ = @import("lib/db/commands.zig");
    _ = @import("lib/glob.zig");
    _ = @import("lib/triggering.zig");
    _ = @import("lib/db/triggers.zig");
    _ = @import("lib/watch.zig");
}
