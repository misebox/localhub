//! `lh trigger`: the commands that Proposal Check and After Merge run.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");

const Args = args_mod.Args;
const commands = db_mod.commands;

pub const usage =
    \\Usage: lh trigger <subcommand> [args]
    \\
    \\  show                 What Proposal Check and After Merge run
    \\  check <name>... | --none [--required | --optional]
    \\                       Proposal Check: the commands to run, in order, when a
    \\                       proposal is made, when its branch has new commits
    \\                       (while `lh serve` runs) and on `lh pr check`. It stops
    \\                       at the first that fails. --required: a proposal is
    \\                       merged only when its newest commit passed. Without
    \\                       names, only --required or --optional changes
    \\  after-merge <name>... | --none
    \\                       After Merge: the commands to run, in order, on the
    \\                       merge commit after each merge. If one runs, the newest
    \\                       merge waits for it
    \\
    \\Both run in a worktree of lh under .localhub/worktrees/, in the background. They
    \\run code that an agent may have written, without asking: keep commands that
    \\hold production keys or passwords out of them.
    \\
;

const Subcommand = enum { show, check, @"after-merge" };

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown trigger subcommand: {s} (run `lh trigger --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .show => "lh trigger show",
        .check => "lh trigger check <name>... | --none [--required | --optional]",
        .@"after-merge" => "lh trigger after-merge <name>... | --none",
    } };
    switch (sub) {
        .show => {
            if (args.next()) |extra| args.unexpected(extra);
        },
        .check => try set(app, &args, .proposal_check),
        .@"after-merge" => try set(app, &args, .after_merge),
    }
    try show(app);
}

fn set(app: *App, args: *Args, trigger: commands.Trigger) !void {
    var ids: std.ArrayList(u32) = .empty;
    var is_none = false;
    var is_required: ?bool = null;
    while (args.next()) |arg| {
        if (args_mod.isFlag(arg, "--none")) {
            is_none = true;
        } else if (trigger == .proposal_check and args_mod.isFlag(arg, "--required")) {
            is_required = true;
        } else if (trigger == .proposal_check and args_mod.isFlag(arg, "--optional")) {
            is_required = false;
        } else if (args_mod.isOption(arg)) {
            args.unexpected(arg);
        } else try ids.append(app.arena, (try commands.get(&app.db, app.arena, arg)).id);
    }
    if (is_none and ids.items.len > 0) app.fail("pass names or --none, not both", .{});
    if (!is_none and ids.items.len == 0 and is_required == null) args.fail();
    try app.begin();
    if (is_none or ids.items.len > 0) try commands.setTrigger(&app.db, app.arena, trigger, ids.items);
    if (is_required) |value| try commands.setCheckRequired(&app.db, value);
    try app.commit();
}

fn show(app: *App) !void {
    for (std.enums.values(commands.Trigger)) |trigger| {
        const list = try commands.listTrigger(&app.db, app.arena, trigger);
        var names: std.ArrayList([]const u8) = .empty;
        for (list) |command| try names.append(app.arena, command.name);
        const text = if (names.items.len > 0) try std.mem.join(app.arena, ", ", names.items) else "nothing";
        try app.print("{s}: {s}", .{ trigger.label(), text });
        if (trigger == .proposal_check and try commands.isCheckRequired(&app.db, app.arena)) try app.print(" (required to merge)", .{});
        try app.print("\n", .{});
    }
}
