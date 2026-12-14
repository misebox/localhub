const std = @import("std");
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

pub const version = "0.1.0";

const Command = enum {
    init,
    update,
    issue,
    review,
    memory,
    status,
    generate,
    track,
    flush,
    @"safe-rm",
    help,
    version,
};

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len < 2) {
        printUsage();
        return;
    }

    const cmd = std.meta.stringToEnum(Command, args[1]) orelse {
        var buf: [256]u8 = undefined;
        var w = std.fs.File.stderr().writer(&buf);
        w.interface.print("[lh] error: unknown command: {s}\n", .{args[1]}) catch {};
        w.interface.flush() catch {};
        printUsage();
        std.process.exit(1);
    };

    const sub_args = args[2..];

    switch (cmd) {
        .init => try init_cmd.run(allocator, sub_args),
        .update => try update_cmd.run(allocator, sub_args),
        .issue => try issue_cmd.run(allocator, sub_args),
        .review => try review_cmd.run(allocator, sub_args),
        .memory => try memory_cmd.run(allocator, sub_args),
        .status => try status_cmd.run(allocator, sub_args),
        .generate => try generate_cmd.run(allocator, sub_args),
        .track => try track_cmd.run(allocator, sub_args),
        .flush => try flush_cmd.run(allocator, sub_args),
        .@"safe-rm" => try safe_rm_cmd.run(allocator, sub_args),
        .help => printUsage(),
        .version => printVersion(),
    }
}

fn printUsage() void {
    const usage =
        \\lh -- localhub workflow manager
        \\
        \\Usage: lh <command> [args]
        \\
        \\Commands:
        \\  init       Initialize .localhub/ in current project
        \\  update     Refresh hooks, commands, and CLAUDE.local.md
        \\  issue      Manage issues (create/list/show/close/comment/block/unblock)
        \\  review     Manage code reviews (start/add/verdict/list/show/diff)
        \\  memory     Manage learned patterns (add/search/list/forget)
        \\  status     Show project status
        \\  track      Record an edited file path
        \\  flush      Write edit summary to current issue
        \\  generate   Output templates (hooks/commands/prompts)
        \\  safe-rm    Safely delete files/directories within project
        \\  help       Show this help
        \\  version    Show version
        \\
    ;
    std.fs.File.stdout().writeAll(usage) catch {};
}

fn printVersion() void {
    std.fs.File.stdout().writeAll("lh " ++ version ++ "\n") catch {};
}
