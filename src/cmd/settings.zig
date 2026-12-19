//! `lh settings`: every setting at once, in the order of the Settings tabs.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const cli = @import("../lib/cli.zig");
const patterns = @import("../lib/patterns.zig");
const command_cmd = @import("command.zig");
const config_cmd = @import("config.zig");
const label_cmd = @import("label.zig");
const memory_cmd = @import("memory.zig");
const policy_cmd = @import("policy.zig");
const trigger_cmd = @import("trigger.zig");

pub const usage =
    \\Usage: lh settings
    \\
    \\Show every setting of the project at once, as the Settings tabs of `lh serve`
    \\do: the policy, the newest 10 patterns of memory, the commands, the triggers,
    \\the labels and the config.
    \\
;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    if (args.len > 0) app.fail("unknown argument: {s} (usage: lh settings)", .{args[0]});
    try app.print("Policy:\n", .{});
    try policy_cmd.show(app.arena, app.io);

    try app.print("\nMemory:\n", .{});
    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    try memory_cmd.writeNewest(&stdout.interface, try patterns.parse(app.arena, try patterns.read(app.arena, app.io)), 10);
    try stdout.interface.flush();

    try app.print("\nCommands:\n", .{});
    try command_cmd.list(app);
    try app.print("\nTriggers:\n", .{});
    try trigger_cmd.list(app);
    try app.print("\nLabels:\n", .{});
    try label_cmd.list(app);
    try app.print("\nGeneral:\n", .{});
    try config_cmd.get(app.arena, app.io, null);
}
