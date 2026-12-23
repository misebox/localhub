const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const policy_cmd = @import("policy.zig");
const print_json = @import("print_json.zig");
const project = @import("../api/project.zig");
const templates = @import("../lib/templates.zig");

pub const usage =
    \\Usage: lh template proposal [--json]
    \\       lh template set proposal <text>
    \\       lh template set proposal --file <path>
    \\
    \\Show or replace the template of the project for proposals: Markdown that the
    \\body of a new proposal starts from in the pages of `lh serve`, and that agents
    \\start from. A proposal does not have to follow it. It is in
    \\.localhub/templates/proposal.md; `lh init` and `lh update` write the default
    \\when the file is missing.
    \\--json: as GET /api/templates/proposal of `lh serve` answers.
    \\
;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    const arena = app.arena;
    const io = app.io;
    if (args.len == 0) cli.fail(io, "usage: lh template proposal [--json] (run `lh template --help`)", .{});
    if (!std.mem.eql(u8, args[0], "set")) {
        const kind = kindOf(app, args[0]);
        if (args.len == 1) return cli.write(io, try templates.fileOf(kind).read(arena, io));
        if (args.len == 2 and args_mod.isFlag(args[1], "--json")) return print_json.answer(app, try project.viewTemplate(app, kind));
        cli.fail(io, "usage: lh template {s} [--json]", .{args[0]});
    }

    if (args.len < 2) cli.fail(io, "usage: lh template set proposal <text> | --file <path>", .{});
    const kind = kindOf(app, args[1]);
    const text = if (args.len == 4 and std.mem.eql(u8, args[2], "--file"))
        try policy_cmd.readText(arena, io, args[3])
    else if (args.len == 3 and !std.mem.startsWith(u8, args[2], "--"))
        args[2]
    else
        cli.fail(io, "usage: lh template set {s} <text> | --file <path>", .{args[1]});
    if (text.len > templates.max_size) cli.fail(io, "a template can have {d} KiB at most", .{templates.max_size >> 10});
    _ = try templates.fileOf(kind).write(arena, io, text, null);
    try cli.print(io, "Saved the {s} template\n", .{args[1]});
}

fn kindOf(app: *App, name: []const u8) templates.Kind {
    return std.meta.stringToEnum(templates.Kind, name) orelse
        cli.fail(app.io, "unknown template: {s} (there is: proposal)", .{name});
}
