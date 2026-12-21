//! `lh label`: the labels of the project.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const labels_api = @import("../api/labels.zig");
const print_json = @import("print_json.zig");

const Args = args_mod.Args;
const labels = db_mod.labels;

pub const usage =
    \\Usage: lh label <subcommand> [args]
    \\
    \\  list [--json]        Every label, with its color and number of issues.
    \\                       --json: as GET /api/labels of `lh serve` answers
    \\  rename <name> <new>  Give a label another name
    \\  color <name> <color> Give a label another color
    \\  delete <name>        Delete a label and take it off its issues
    \\
    \\Labels are names of your own to group issues.
    \\`lh issue edit <id> --add-label <name>` adds one, and a new name makes a
    \\label. A name has up to 16 characters;
    \\spaces around it are dropped and case does not matter. A project has up to
    \\100 labels.
    \\
    \\Colors: red, orange, amber, yellow, lime, green, emerald, teal, cyan, sky,
    \\blue, indigo, violet, purple, magenta, rose. A new label gets the one that
    \\the fewest labels have.
    \\
;

const Subcommand = enum { list, rename, color, delete };

pub fn run(app: *App, list_args: []const [:0]const u8) anyerror!void {
    if (list_args.len == 0) return cli.write(app.io, usage);
    const sub = std.meta.stringToEnum(Subcommand, list_args[0]) orelse
        app.fail("unknown label subcommand: {s} (run `lh label --help`)", .{list_args[0]});
    var args: Args = .{ .io = app.io, .list = list_args[1..], .usage = switch (sub) {
        .list => "lh label list [--json]",
        .rename => "lh label rename <name> <new>",
        .color => "lh label color <name> <color>",
        .delete => "lh label delete <name>",
    } };
    if (sub == .list) return if (args.restIsJson()) print_json.answer(app, try labels_api.list(app)) else list(app);
    const name = args.next() orelse args.fail();
    const value = if (sub == .rename or sub == .color) args.next() orelse args.fail() else "";
    if (args.next()) |extra| args.unexpected(extra);
    switch (sub) {
        .list => unreachable, // above
        .rename => {
            try app.begin();
            const label = try labels.rename(&app.db, app.arena, name, value);
            try app.commit();
            try app.print("Renamed the label to {s}\n", .{label.name});
        },
        .color => {
            try app.begin();
            const label = try labels.setColor(&app.db, app.arena, name, try labels.parseColor(&app.db, value));
            try app.commit();
            try app.print("{s} is {t} now\n", .{ label.name, label.color });
        },
        .delete => {
            try app.begin();
            const label = try labels.get(&app.db, app.arena, name);
            try labels.delete(&app.db, app.arena, name);
            try app.commit();
            try app.print("Deleted the label {s}\n", .{label.name});
        },
    }
}

pub fn list(app: *App) !void {
    const all = try labels.list(&app.db, app.arena);
    if (all.len == 0) return app.print("No labels. `lh issue edit <id> --add-label <name>` makes one.\n", .{});
    for (all) |label| {
        try app.print("{s}  {t}  {d} issue{s}\n", .{ label.name, label.color, label.issue_count, if (label.issue_count == 1) "" else "s" });
    }
}
