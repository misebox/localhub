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

pub const version = @import("build_options").version;

const Command = enum {
    init,
    update,
    uninstall,
    issue,
    review,
    memory,
    status,
    generate,
    track,
    flush,
    @"safe-rm",
    @"check-deny",
    help,
    version,
};

const usage =
    \\lh -- localhub workflow manager
    \\
    \\Usage: lh <command> [args]
    \\
    \\Commands:
    \\  init       Initialize .localhub/ in current project
    \\  update     Refresh hooks, commands, and CLAUDE.local.md
    \\  uninstall  Remove what init/update set up ([--dry-run] [--purge] to delete .localhub/ too)
    \\  issue      Manage issues (create/list/show/close/comment/block/unblock)
    \\  review     Manage code reviews (start/add/verdict/list/show/diff)
    \\  memory     Manage learned patterns (add/search/list/forget)
    \\  status     Show project status
    \\  track      Record an edited file path
    \\  flush      Write edit summary to current issue
    \\  generate   Output templates (hooks/commands/prompts)
    \\  safe-rm    Safely delete files/directories within project
    \\  check-deny PreToolUse hook: deny destructive Bash commands (reads hook JSON)
    \\  help       Show this help
    \\  version    Show version
    \\
;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len < 2) {
        try cli.write(io, usage);
        return;
    }

    const cmd = std.meta.stringToEnum(Command, args[1]) orelse
        cli.fail(io, "unknown command: {s} (run `lh help`)", .{args[1]});

    switch (cmd) {
        .issue, .review, .memory, .status, .update, .uninstall => {
            if (!try paths.enterProjectRoot(gpa, io)) {
                cli.fail(io, "not a localhub project (run `lh init` first)", .{});
            }
        },
        // Hooks run in every project; outside a localhub project they do nothing.
        .track, .flush => if (!try paths.enterProjectRoot(gpa, io)) return,
        .init, .generate, .@"safe-rm", .@"check-deny", .help, .version => {},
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
        .generate => try generate_cmd.run(io, sub_args),
        .track => try track_cmd.run(gpa, io, sub_args),
        .flush => try flush_cmd.run(gpa, io, sub_args),
        .@"safe-rm" => try safe_rm_cmd.run(gpa, io, sub_args),
        .@"check-deny" => try check_deny_cmd.run(gpa, io, sub_args),
        .help => try cli.write(io, usage),
        .version => try cli.write(io, "lh " ++ version ++ "\n"),
    }
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("lib/exclude.zig");
    _ = @import("lib/date.zig");
    _ = @import("lib/ids.zig");
    _ = @import("cmd/issue.zig");
    _ = @import("cmd/review.zig");
    _ = @import("cmd/memory.zig");
    _ = @import("cmd/flush.zig");
    _ = @import("cmd/safe_rm.zig");
    _ = @import("cmd/check_deny.zig");
    _ = @import("cmd/uninstall.zig");
    _ = @import("lib/issues.zig");
    _ = @import("cmd/update.zig");
}
