//! `lh trigger`: commands that run in order on events of proposals.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const commands_api = @import("../api/commands.zig");
const db_mod = @import("../lib/db.zig");
const print_json = @import("print_json.zig");
const triggering = @import("../lib/triggering.zig");

const Args = args_mod.Args;
const commands = db_mod.commands;
const triggers = db_mod.triggers;

pub const usage =
    \\Usage: lh trigger <subcommand> [args]
    \\
    \\A trigger runs commands in order, in the background, when one of its events
    \\comes and its branch and path patterns match.
    \\
    \\  list [--json]        The triggers
    \\  show <name> [--json] One trigger
    \\  add <name> --on <event>... --command <name>... [--branch <pattern>]...
    \\      [--path <pattern>]...
    \\                       Add a trigger. The events, one or more:
    \\                         proposal  a proposal was made or has new commits
    \\                                   (seen by `lh serve`), or `lh pr check`
    \\                         approved  its newest commit was approved
    \\                         merged    it was merged
    \\                         closed    it was closed without a merge
    \\                       --branch: matches the base branch of the proposal.
    \\                       --path: matches the changed files. `*` is any text
    \\                       but /, `**` any text, `?` one character but /, a
    \\                       leading `!` excludes, and the last line that matches
    \\                       decides. No patterns match all. 16 at most
    \\  edit <name> [--name <new>] [--on <event>...] [--command <name>]...
    \\      [--branch <pattern>]... [--no-branches] [--path <pattern>]... [--no-paths]
    \\                       Change a trigger. --on, --command, --branch and --path
    \\                       replace the lists
    \\  require <name>... | --none
    \\                       Replace the triggers required to merge: a proposal is
    \\                       merged only when each of them that matches passed on
    \\                       proposal at its newest commit. Only triggers on
    \\                       proposal. A trigger without proposal is not required
    \\  remove <name>        Delete a trigger. Its running jobs go on
    \\
    \\Each job runs in its own worktree of lh under .localhub/worktrees/, with
    \\LH_EVENT, LH_TRIGGER, LH_BRANCH, LH_BASE_BRANCH, LH_COMMIT and LH_PROPOSAL
    \\set. Jobs run code that an agent may have written, without asking: keep
    \\commands that hold production keys or passwords out of them.
    \\
    \\--json: as GET /api/triggers of `lh serve` answers; show gives
    \\{"trigger": ...} with one trigger of that list.
    \\
;

const Subcommand = enum { list, show, add, edit, require, remove };

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown trigger subcommand: {s} (run `lh trigger --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .list => "lh trigger list [--json]",
        .show => "lh trigger show <name> [--json]",
        .add => "lh trigger add <name> --on <event>... --command <name>... [--branch <pattern>]... [--path <pattern>]...",
        .edit => "lh trigger edit <name> [--name <new>] [--on <event>...] [--command <name>]... [--branch <pattern>]... [--no-branches] [--path <pattern>]... [--no-paths]",
        .require => "lh trigger require <name>... | --none",
        .remove => "lh trigger remove <name>",
    } };
    switch (sub) {
        .list => if (args.restIsJson()) try print_json.answer(app, try commands_api.viewTriggers(app)) else try list(app),
        .show => {
            const name = args.next() orelse args.fail();
            if (args.restIsJson()) return print_json.answer(app, try commands_api.viewOneTrigger(app, name));
            try show(app, try triggers.get(&app.db, app.arena, name));
        },
        .add => {
            const name = args.next() orelse args.fail();
            var fields = try readOptions(app, &args);
            fields.name = name;
            const id = try triggering.save(app, null, fields);
            try app.print("Added ", .{});
            try show(app, try triggers.getById(&app.db, app.arena, id));
        },
        .edit => {
            const trigger = try triggers.get(&app.db, app.arena, args.next() orelse args.fail());
            _ = try triggering.save(app, trigger, try readOptions(app, &args));
            try app.print("Changed ", .{});
            try show(app, try triggers.getById(&app.db, app.arena, trigger.id));
        },
        .require => {
            var names: std.ArrayList([]const u8) = .empty;
            var is_none = false;
            while (args.next()) |arg| {
                if (args_mod.isFlag(arg, "--none")) {
                    is_none = true;
                } else if (args_mod.isOption(arg)) args.unexpected(arg) else try names.append(app.arena, arg);
            }
            if (is_none == (names.items.len > 0)) args.fail();
            try triggering.require(app, names.items);
            const required = try triggers.listRequiredNames(&app.db, app.arena);
            if (required.len == 0) return app.print("No trigger is required to merge\n", .{});
            try app.print("Required to merge: {s}\n", .{try std.mem.join(app.arena, ", ", required)});
        },
        .remove => {
            const trigger = try triggers.get(&app.db, app.arena, onlyName(&args));
            try triggering.remove(app, trigger);
            try app.print("Removed {s}\n", .{trigger.name});
        },
    }
}

fn onlyName(args: *Args) []const u8 {
    const name = args.next() orelse args.fail();
    if (args.next()) |extra| args.unexpected(extra);
    return name;
}

fn readOptions(app: *App, args: *Args) !triggers.Fields {
    var fields: triggers.Fields = .{};
    var command_ids: std.ArrayList(u32) = .empty;
    var branches: std.ArrayList([]const u8) = .empty;
    var paths: std.ArrayList([]const u8) = .empty;
    var events: std.ArrayList(triggers.Event) = .empty;
    // After --command and --on, more values may follow without them.
    var takes: enum { none, commands, events } = .none;
    while (args.next()) |arg| {
        const follows = !args_mod.isOption(arg);
        const command = if (takes == .commands and follows) arg else args.option(arg, "--command");
        const event = if (takes == .events and follows) arg else if (command == null) args.option(arg, "--on") else null;
        takes = if (command != null) .commands else if (event != null) .events else .none;
        if (command) |name| {
            try command_ids.append(app.arena, (try commands.get(&app.db, app.arena, name)).id);
            fields.command_ids = command_ids.items;
        } else if (event) |name| {
            try events.append(app.arena, std.meta.stringToEnum(triggers.Event, name) orelse
                app.fail("there is no event {s}: proposal, approved, merged or closed", .{name}));
            fields.events = events.items;
        } else if (args.option(arg, "--name")) |value| {
            fields.name = value;
        } else if (args.option(arg, "--branch")) |value| {
            try branches.append(app.arena, value);
            fields.branches = branches.items;
        } else if (args_mod.isFlag(arg, "--no-branches")) {
            fields.branches = &.{};
        } else if (args.option(arg, "--path")) |value| {
            try paths.append(app.arena, value);
            fields.paths = paths.items;
        } else if (args_mod.isFlag(arg, "--no-paths")) {
            fields.paths = &.{};
        } else args.unexpected(arg);
    }
    return fields;
}

/// "check  on proposal, approved: test, lint (required)" per trigger.
pub fn list(app: *App) !void {
    const all = try triggers.list(&app.db, app.arena);
    if (all.len == 0) return app.print("No triggers. Add one with `lh trigger add <name> --on <event> --command <name>`\n", .{});
    var width: usize = 0;
    for (all) |trigger| width = @max(width, trigger.name.len);
    for (all) |trigger| {
        try app.print("{s}", .{trigger.name});
        for (0..width - trigger.name.len + 2) |_| try app.print(" ", .{});
        try app.print("on {s}: {s}", .{ try eventNames(app, trigger), try commandNames(app, trigger) });
        if (trigger.is_required) try app.print(" (required)", .{});
        try app.print("\n", .{});
    }
}

fn show(app: *App, trigger: triggers.Trigger) !void {
    try app.print("{s}\n  on:        {s}\n", .{ trigger.name, try eventNames(app, trigger) });
    try showPatterns(app, "branch:    ", try triggers.listPatterns(&app.db, app.arena, trigger.id, .branch));
    try showPatterns(app, "path:      ", try triggers.listPatterns(&app.db, app.arena, trigger.id, .path));
    try app.print("  commands:  {s}\n", .{try commandNames(app, trigger)});
    if (trigger.is_required) try app.print("  required to merge\n", .{});
}

fn showPatterns(app: *App, label: []const u8, patterns: []const []const u8) !void {
    if (patterns.len == 0) return app.print("  {s}all\n", .{label});
    for (patterns) |pattern| try app.print("  {s}{s}\n", .{ label, pattern });
}

fn eventNames(app: *App, trigger: triggers.Trigger) ![]const u8 {
    const events = try triggers.listEvents(&app.db, app.arena, trigger.id);
    const names = try app.arena.alloc([]const u8, events.len);
    for (events, names) |event, *name| name.* = @tagName(event);
    return std.mem.join(app.arena, ", ", names);
}

fn commandNames(app: *App, trigger: triggers.Trigger) ![]const u8 {
    const list_of = try triggers.listCommands(&app.db, app.arena, trigger.id);
    const names = try app.arena.alloc([]const u8, list_of.len);
    for (list_of, names) |command, *name| name.* = command.name;
    return std.mem.join(app.arena, ", ", names);
}
