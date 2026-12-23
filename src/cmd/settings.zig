//! `lh settings`: every setting at once, in the order of the Settings tabs.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const commands_api = @import("../api/commands.zig");
const json = @import("../lib/json.zig");
const labels_api = @import("../api/labels.zig");
const patterns = @import("../lib/patterns.zig");
const print_json = @import("print_json.zig");
const project = @import("../api/project.zig");
const command_cmd = @import("command.zig");
const config_cmd = @import("config.zig");
const label_cmd = @import("label.zig");
const memory_cmd = @import("memory.zig");
const policy_cmd = @import("policy.zig");
const templates = @import("../lib/templates.zig");
const trigger_cmd = @import("trigger.zig");

/// The patterns of memory it shows, the newest.
const shown_patterns = 10;

pub const usage =
    \\Usage: lh settings [--json]
    \\
    \\Show every setting of the project at once, as the Settings tabs of `lh serve`
    \\do: the policy, the proposal template, the newest 10 patterns of memory, the
    \\commands, the triggers, the labels and the config.
    \\
    \\--json: one object with the keys policy, templates, memory, commands, triggers,
    \\labels and config, each as the --json of its own command; templates is
    \\{"proposal": <the template>}; memory is
    \\{"total": <number of patterns>, "patterns": [the newest 10]}.
    \\
;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    var is_json = false;
    for (args) |arg| {
        if (args_mod.isFlag(arg, "--json")) is_json = true else app.fail("unknown argument: {s} (usage: lh settings [--json])", .{arg});
    }
    const found = try patterns.parse(app.arena, try patterns.read(app.arena, app.io));
    if (is_json) {
        var config: std.Io.Writer.Allocating = .init(app.arena);
        try config_cmd.writeJson(&config.writer, app.config, null);
        return print_json.answer(app, try json.text(app.arena, .{
            .policy = json.Raw{ .json = try project.viewPolicy(app) },
            .templates = .{ .proposal = json.Raw{ .json = try project.viewTemplate(app, .proposal) } },
            .memory = try memory_cmd.viewNewest(app.arena, found, shown_patterns),
            .commands = json.Raw{ .json = try commands_api.list(app) },
            .triggers = json.Raw{ .json = try commands_api.viewTriggers(app) },
            .labels = json.Raw{ .json = try labels_api.list(app) },
            .config = json.Raw{ .json = config.written() },
        }));
    }

    try app.print("Policy:\n", .{});
    try policy_cmd.show(app.arena, app.io);
    try app.print("\nProposal template:\n", .{});
    try cli.write(app.io, try templates.fileOf(.proposal).read(app.arena, app.io));

    try app.print("\nMemory:\n", .{});
    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    try memory_cmd.writeNewest(&stdout.interface, found, shown_patterns);
    try stdout.interface.flush();

    try app.print("\nCommands:\n", .{});
    try command_cmd.list(app);
    try app.print("\nTriggers:\n", .{});
    try trigger_cmd.list(app);
    try app.print("\nLabels:\n", .{});
    try label_cmd.list(app);
    try app.print("\nGeneral:\n", .{});
    try config_cmd.get(app.io, app.config, null);
}
