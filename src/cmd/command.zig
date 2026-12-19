//! `lh command`: the commands that `lh run`, the pages and the triggers run.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const commands_api = @import("../api/commands.zig");
const db_mod = @import("../lib/db.zig");
const print_json = @import("print_json.zig");
const running = @import("../lib/running.zig");

const Args = args_mod.Args;
const commands = db_mod.commands;

pub const usage =
    \\Usage: lh command <subcommand> [args]
    \\
    \\A command is one line of shell with a name, such as `bun test` named test.
    \\`lh run <name>` runs it here; the pages of `lh serve` run it on a branch,
    \\and triggers run it on events, in order with others (`lh trigger`).
    \\
    \\  list [--json]        The commands
    \\  show <name> [--json] One command with its environment
    \\  add <name> <command> [--description <text>] [--dir <path>]
    \\      [--env-file <path>]... [--env <NAME=value>]... [--shortcut]
    \\                       Add a command. A name has letters, digits, _, . and -
    \\                       and starts with a letter or a digit. --description:
    \\                       what it is for, one line of up to 200 characters.
    \\                       --dir: where it runs, from the root of the worktree.
    \\                       --env-file: read before it runs, from the root of the
    \\                       repository. --env: set for it, after the files.
    \\                       --shortcut: a button on the overview page
    \\  edit <name> [--name <new>] [--command <command>] [--description <text>]
    \\      [--dir <path>] [--env-file <path>]... [--no-env-files]
    \\      [--env <NAME=value>]... [--no-env] [--shortcut | --no-shortcut]
    \\                       Change a command. --env-file and --env replace the lists
    \\  remove <name>        Delete a command with its runs and logs. Take it out of
    \\                       the triggers first
    \\
    \\--json: as GET /api/commands and /api/commands/<name> of `lh serve` answer.
    \\
;

const Subcommand = enum { list, show, add, edit, remove };

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown command subcommand: {s} (run `lh command --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .list => "lh command list [--json]",
        .show => "lh command show <name> [--json]",
        .add => "lh command add <name> <command> [--description <text>] [--dir <path>] [--env-file <path>]... [--env <NAME=value>]... [--shortcut]",
        .edit => "lh command edit <name> [--name <new>] [--command <command>] [--description <text>] [--dir <path>] [--env-file <path>]... [--no-env-files] [--env <NAME=value>]... [--no-env] [--shortcut | --no-shortcut]",
        .remove => "lh command remove <name>",
    } };
    switch (sub) {
        .list => if (args.restIsJson()) try print_json.answer(app, try commands_api.list(app)) else try list(app),
        .show => {
            const name = args.next() orelse args.fail();
            if (args.restIsJson()) return print_json.answer(app, try commands_api.view(app, name));
            try show(app, try commands.get(&app.db, app.arena, name));
        },
        .add => try add(app, &args),
        .edit => try edit(app, &args),
        .remove => {
            const command = try commands.get(&app.db, app.arena, onlyName(&args));
            try running.remove(app, command);
            try app.print("Removed {s}\n", .{command.name});
        },
    }
}

fn onlyName(args: *Args) []const u8 {
    const name = args.next() orelse args.fail();
    if (args.next()) |extra| args.unexpected(extra);
    return name;
}

pub fn list(app: *App) !void {
    const all = try commands.list(&app.db, app.arena);
    if (all.len == 0) return app.print("No commands. Add one with `lh command add <name> <command>`\n", .{});
    var width: usize = 0;
    for (all) |command| width = @max(width, command.name.len);
    for (all) |command| {
        try app.print("{s}", .{command.name});
        for (0..width - command.name.len + 2) |_| try app.print(" ", .{});
        try app.print("{s}", .{command.line});
        var notes: std.ArrayList([]const u8) = .empty;
        if (command.is_shortcut) try notes.append(app.arena, "shortcut");
        for (try db_mod.triggers.listNamesWith(&app.db, app.arena, command.id)) |name| {
            try notes.append(app.arena, try std.fmt.allocPrint(app.arena, "trigger {s}", .{name}));
        }
        if (notes.items.len > 0) try app.print("  ({s})", .{try std.mem.join(app.arena, ", ", notes.items)});
        try app.print("\n", .{});
        if (command.description.len > 0) {
            for (0..width + 2) |_| try app.print(" ", .{});
            try app.print("{s}\n", .{command.description});
        }
    }
}

fn show(app: *App, command: commands.Command) !void {
    try app.print("{s}\n", .{command.name});
    if (command.description.len > 0) try app.print("  about:     {s}\n", .{command.description});
    try app.print("  command:   {s}\n  directory: {s}\n", .{ command.line, if (command.dir.len > 0) command.dir else "." });
    for (try commands.listEnvFiles(&app.db, app.arena, command.id)) |path| try app.print("  env file:  {s}\n", .{path});
    for (try commands.listEnv(&app.db, app.arena, command.id)) |variable| try app.print("  env:       {s}={s}\n", .{ variable.name, variable.value });
    if (command.is_shortcut) try app.print("  shortcut on the overview page\n", .{});
}

fn add(app: *App, args: *Args) !void {
    const name = args.next() orelse args.fail();
    const line = args.next() orelse args.fail();
    var fields = try readOptions(app, args);
    fields.name = name;
    fields.line = line;
    const id = try running.save(app, null, fields);
    try app.print("Added {s}\n", .{(try commands.getById(&app.db, app.arena, id)).name});
}

fn edit(app: *App, args: *Args) !void {
    const command = try commands.get(&app.db, app.arena, args.next() orelse args.fail());
    const fields = try readOptions(app, args);
    _ = try running.save(app, command, fields);
    try app.print("Changed {s}\n", .{(try commands.getById(&app.db, app.arena, command.id)).name});
}

fn readOptions(app: *App, args: *Args) !commands.Fields {
    var fields: commands.Fields = .{};
    var env_files: std.ArrayList([]const u8) = .empty;
    var env: std.ArrayList(commands.EnvVar) = .empty;
    while (args.next()) |arg| {
        if (args.option(arg, "--name")) |value| {
            fields.name = value;
        } else if (args.option(arg, "--command")) |value| {
            fields.line = value;
        } else if (args.option(arg, "--description")) |value| {
            fields.description = value;
        } else if (args.option(arg, "--dir")) |value| {
            fields.dir = value;
        } else if (args.option(arg, "--env-file")) |value| {
            try env_files.append(app.arena, value);
            fields.env_files = env_files.items;
        } else if (args_mod.isFlag(arg, "--no-env-files")) {
            fields.env_files = &.{};
        } else if (args.option(arg, "--env")) |value| {
            const equals = std.mem.findScalar(u8, value, '=') orelse app.fail("--env takes NAME=value: {s}", .{value});
            try env.append(app.arena, .{ .name = value[0..equals], .value = value[equals + 1 ..] });
            fields.env = env.items;
        } else if (args_mod.isFlag(arg, "--no-env")) {
            fields.env = &.{};
        } else if (args_mod.isFlag(arg, "--shortcut")) {
            fields.is_shortcut = true;
        } else if (args_mod.isFlag(arg, "--no-shortcut")) {
            fields.is_shortcut = false;
        } else args.unexpected(arg);
    }
    return fields;
}
