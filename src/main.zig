const std = @import("std");
const cli = @import("lib/cli.zig");
const paths = @import("lib/paths.zig");
const init_cmd = @import("cmd/init.zig");
const issue_cmd = @import("cmd/issue.zig");
const review_cmd = @import("cmd/review.zig");
const memory_cmd = @import("cmd/memory.zig");
const status_cmd = @import("cmd/status.zig");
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
const review_watch_cmd = @import("cmd/review_watch.zig");
const serve_cmd = @import("cmd/serve.zig");

pub const version = @import("build_options").version;

const Command = enum {
    init,
    update,
    uninstall,
    issue,
    review,
    memory,
    status,
    serve,
    config,
    generate,
    track,
    flush,
    @"safe-rm",
    @"check-deny",
    @"log-permission",
    @"review-watch",
    guide,
    help,
    version,
};

const usage =
    \\lh -- issues, reviews and notes for one git repository, kept in .localhub/
    \\
    \\Usage: lh <command> [args]
    \\
    \\Typical flow:
    \\  lh issue create "Add login"     write down a task (no branch yet)
    \\  lh issue start 1                create its branch and switch to it
    \\  ... edit and commit ...
    \\  lh review start --issue 1       save the changes as a review
    \\  lh issue close 1
    \\
    \\Daily work:
    \\  issue      create, import, start, list, show, comment, block, unblock, close
    \\  review     start, add, verdict, list, show, diff
    \\  status     Base branch, current branch and counts of issues, reviews, patterns
    \\  memory     add, search, list, forget learned patterns
    \\  serve      Show issues and reviews in the browser, always current
    \\
    \\Setup:
    \\  init       Set up lh in this repository (`lh init --help` lists every file)
    \\  config     Show or change settings such as base_branch (get, set)
    \\  update     Refresh hooks, slash commands and CLAUDE.local.md after upgrading lh
    \\  uninstall  Remove what init and update set up (--purge: .localhub/ too)
    \\
    \\Run by Claude Code hooks, not by hand:
    \\  track           Record an edited file path
    \\  flush           Add a summary of edited files to the current branch's issue
    \\  check-deny      Deny destructive Bash commands
    \\  log-permission  Log permission prompts
    \\  review-watch    Tell a session that a review it started was cancelled
    \\
    \\Other:
    \\  safe-rm    Delete files inside the current directory or /tmp
    \\  generate   Print the hook, slash command and prompt templates
    \\  guide      How to use lh, task by task (`lh guide <topic>` for one)
    \\  help       This help (`lh help <command>` for one command)
    \\  version    Show the version
    \\
    \\New to lh: lh guide.  Every option of a command: lh <command> --help
    \\
;

fn commandUsage(cmd: Command) []const u8 {
    return switch (cmd) {
        .init => init_cmd.usage,
        .update =>
        \\Usage: lh update [--dry-run]
        \\
        \\Refresh hooks, slash commands and CLAUDE.local.md. Files you edited are
        \\kept; the new version is written next to them as .lh-new.
        \\  --dry-run  Show what would change without writing anything
        \\
        ,
        .uninstall =>
        \\Usage: lh uninstall [--dry-run] [--purge]
        \\
        \\Remove what init and update set up. Files you edited are kept.
        \\  --dry-run  Show what would change without changing anything
        \\  --purge    Also delete .localhub/ (issues, reviews, memory)
        \\
        ,
        .status =>
        \\Usage: lh status [--web [--no-open]]
        \\
        \\Show the base branch, current branch, and counts of issues, reviews and patterns.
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
        \\Stop hook: add a summary of edited files to the current branch's issue.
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
        \\to .localhub/hooks/permission.log, such as
        \\  2026-12-14T13:05:09 Bash(git:*) | git push origin main
        \\Commands are cut to 200 characters; the log keeps its newest part when it
        \\passes 256 KiB. Outside a localhub project it does nothing.
        \\
        ,
        .issue => issue_cmd.usage,
        .config => config_cmd.usage,
        .guide => guide_cmd.usage,
        .@"review-watch" => review_watch_cmd.usage,
        .serve => serve_cmd.usage,
        .review => review_cmd.usage,
        .memory => memory_cmd.usage,
        .generate => generate_cmd.usage,
        .@"safe-rm" => safe_rm_cmd.usage,
        .help, .version => usage,
    };
}

fn isHelpFlag(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h");
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len < 2 or isHelpFlag(args[1])) {
        try cli.write(io, usage);
        return;
    }

    const cmd = std.meta.stringToEnum(Command, args[1]) orelse
        cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[1]});

    // --help anywhere shows the command's help instead of running it, so `lh init --help` cannot init.
    for (args[2..]) |arg| {
        if (isHelpFlag(arg)) return cli.write(io, commandUsage(cmd));
    }
    if (cmd == .help and args.len > 2) {
        const target = std.meta.stringToEnum(Command, args[2]) orelse
            cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[2]});
        return cli.write(io, commandUsage(target));
    }

    paths.invocation_dir = try std.process.currentPathAlloc(io, init.arena.allocator());

    switch (cmd) {
        .issue, .review, .memory, .status, .update, .uninstall, .config, .serve => {
            if (!try paths.enterProjectRoot(gpa, io)) {
                cli.fail(io, "not a localhub project (run `lh init` first)", .{});
            }
        },
        // Hooks run in every project; outside a localhub project they do nothing.
        .track, .flush, .@"log-permission", .@"review-watch" => if (!try paths.enterProjectRoot(gpa, io)) return,
        .init, .generate, .@"safe-rm", .@"check-deny", .guide, .help, .version => {},
    }

    dispatch(cmd, gpa, io, args[2..]) catch |err| {
        cli.fail(io, "{s} failed: {s}", .{ args[1], @errorName(err) });
    };
}

fn dispatch(cmd: Command, gpa: std.mem.Allocator, io: std.Io, sub_args: []const [:0]const u8) !void {
    switch (cmd) {
        .init => try init_cmd.run(gpa, io, sub_args),
        .update => try update_cmd.run(gpa, io, sub_args),
        .uninstall => try uninstall_cmd.run(gpa, io, sub_args),
        .issue => try issue_cmd.run(gpa, io, sub_args),
        .review => try review_cmd.run(gpa, io, sub_args),
        .memory => try memory_cmd.run(gpa, io, sub_args),
        .status => try status_cmd.run(gpa, io, sub_args),
        .serve => try serve_cmd.run(gpa, io, sub_args),
        .config => try config_cmd.run(gpa, io, sub_args),
        .guide => try guide_cmd.run(io, sub_args),
        .generate => try generate_cmd.run(io, sub_args),
        .track => try track_cmd.run(gpa, io, sub_args),
        .flush => try flush_cmd.run(gpa, io, sub_args),
        .@"safe-rm" => try safe_rm_cmd.run(gpa, io, sub_args),
        .@"check-deny" => try check_deny_cmd.run(gpa, io, sub_args),
        .@"log-permission" => try log_permission_cmd.run(gpa, io, sub_args),
        .@"review-watch" => try review_watch_cmd.run(gpa, io, sub_args),
        .help => try cli.write(io, usage),
        .version => try cli.write(io, "lh " ++ version ++ "\n"),
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("lib/exclude.zig");
    _ = @import("lib/date.zig");
    _ = @import("lib/db.zig");
    _ = @import("lib/ids.zig");
    _ = @import("cmd/issue.zig");
    _ = @import("cmd/review.zig");
    _ = @import("cmd/review_view.zig");
    _ = @import("lib/diff.zig");
    _ = @import("lib/diff_html.zig");
    _ = @import("lib/commits.zig");
    _ = @import("cmd/review_watch.zig");
    _ = @import("cmd/web.zig");
    _ = @import("cmd/serve.zig");
    _ = @import("lib/html.zig");
    _ = @import("lib/refs.zig");
    _ = @import("lib/history.zig");
    _ = @import("cmd/memory.zig");
    _ = @import("cmd/flush.zig");
    _ = @import("cmd/safe_rm.zig");
    _ = @import("cmd/check_deny.zig");
    _ = @import("cmd/uninstall.zig");
    _ = @import("cmd/log_permission.zig");
    _ = @import("lib/issues.zig");
    _ = @import("cmd/update.zig");
    _ = @import("cmd/config.zig");
    _ = @import("cmd/guide.zig");
}
