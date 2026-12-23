const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const cli = @import("../lib/cli.zig");
const paths = @import("../lib/paths.zig");
const policy = @import("../lib/policy.zig");
const print_json = @import("print_json.zig");
const project = @import("../api/project.zig");

const Io = std.Io;

pub const usage =
    \\Usage: lh policy [--json]
    \\       lh policy set <text>
    \\       lh policy set --file <path>
    \\
    \\Show or replace the policy of the project: Markdown with the rules for all its
    \\work. Claude Code reads it when a session starts. It is in .localhub/policy.md.
    \\--json: as GET /api/policy of `lh serve` answers.
    \\
;

pub fn run(app: *App, args: []const [:0]const u8) anyerror!void {
    const arena = app.arena;
    const io = app.io;
    if (args.len == 0) return show(arena, io);
    if (args.len == 1 and args_mod.isFlag(args[0], "--json")) return print_json.answer(app, try project.viewPolicy(app));
    if (!std.mem.eql(u8, args[0], "set")) cli.fail(io, "unknown policy subcommand: {s} (run `lh policy --help`)", .{args[0]});

    const text = if (args.len == 3 and std.mem.eql(u8, args[1], "--file"))
        try readText(arena, io, args[2])
    else if (args.len == 2 and !std.mem.startsWith(u8, args[1], "--"))
        args[1]
    else
        cli.fail(io, "usage: lh policy set <text> | --file <path>", .{});
    if (text.len > policy.max_size) cli.fail(io, "a policy can have {d} KiB at most", .{policy.max_size >> 10});
    _ = try policy.write(arena, io, text, null);
    try cli.write(io, "Saved the policy\n");
}

pub fn show(arena: std.mem.Allocator, io: Io) !void {
    const text = try policy.read(arena, io);
    try cli.write(io, if (text.len > 0) text else "No policy. Write one with `lh policy set` or in the pages of `lh serve`.\n");
}

pub fn readText(arena: std.mem.Allocator, io: Io, path: []const u8) ![]const u8 {
    const full = try paths.fromInvocation(arena, path);
    return Io.Dir.cwd().readFileAlloc(io, full, arena, .limited(1 << 20)) catch |err|
        cli.fail(io, "cannot read {s}: {t}", .{ path, err });
}
