//! `lh agent wait`: ends when someone asks an agent to look.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const args_mod = @import("../lib/args.zig");
const ask_watch = @import("ask_watch.zig");
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");

const items = db_mod.items;

const syntax = "lh agent wait [<id>...]";
const poll_interval: std.Io.Duration = .fromSeconds(1);

pub const usage = "Usage: " ++ syntax ++
    \\
    \\
    \\Wait until someone asks an agent to look at one of these issues and
    \\proposals with `lh agent ask` or the "Ask agent" button, then print the request.
    \\Without <id>, wait for a request on any. It ends at once if one waits already.
    \\An agent runs this in the background while it waits for an answer.
    \\
;

pub fn run(app: *App, list: []const [:0]const u8) anyerror!void {
    var args: args_mod.Args = .{ .io = app.io, .list = list, .usage = syntax };
    var ids: std.ArrayList(u32) = .empty;
    while (args.next()) |arg| {
        const target = args_mod.parseTarget(arg) orelse args.unexpected(arg);
        if (target.comment != null) args.unexpected(arg);
        try ids.append(app.arena, target.item);
    }

    var poll_arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer poll_arena.deinit();
    while (!try printRequests(app, poll_arena.allocator(), ids.items)) {
        _ = poll_arena.reset(.retain_capacity);
        try app.io.sleep(poll_interval, .awake);
    }
}

/// Whether there were any. Refuses if one of the items is deleted.
fn printRequests(app: *App, arena: std.mem.Allocator, ids: []const u32) !bool {
    for (ids) |id| _ = try items.getLive(&app.db, arena, id);
    var buffer: [4096]u8 = undefined;
    var stdout = cli.stdoutWriter(app.io, &buffer);
    var has_any = false;
    for (try items.listRequests(&app.db, arena)) |request| {
        if (ids.len > 0 and std.mem.findScalar(u32, ids, request.item) == null) continue;
        try ask_watch.writeRequest(&stdout.interface, request);
        has_any = true;
    }
    try stdout.interface.flush();
    return has_any;
}
