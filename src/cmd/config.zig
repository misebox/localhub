const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");

pub const usage =
    \\Usage: lh config get [<key>]
    \\       lh config set <key> <value>
    \\
    \\Show or change .localhub/config.
    \\
    \\Keys:
    \\  base_branch             Branch that issue branches start from and proposals
    \\                          merge into. "" uses main or master
    \\  repository_name         Name shown by `lh status` and the pages
    \\  require_resolved        true: unresolved comments stop an approval and a merge
    \\  delete_branch_on_merge  true: a merge deletes the branch of the proposal
    \\  version                 lh version that wrote the files (read-only)
    \\
;

const Key = enum { repository_name, version, base_branch, require_resolved, delete_branch_on_merge };

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, usage);
    const sub = args[0];
    if (std.mem.eql(u8, sub, "get")) {
        if (args.len > 2) cli.fail(io, "usage: lh config get [<key>]", .{});
        try get(allocator, io, if (args.len == 2) parseKey(io, args[1]) else null);
    } else if (std.mem.eql(u8, sub, "set")) {
        if (args.len != 3) cli.fail(io, "usage: lh config set <key> <value>", .{});
        try set(allocator, io, parseKey(io, args[1]), args[2]);
    } else {
        cli.fail(io, "unknown config subcommand: {s} (run `lh config --help`)", .{sub});
    }
}

fn parseKey(io: Io, text: []const u8) Key {
    return std.meta.stringToEnum(Key, text) orelse
        cli.fail(io, "unknown key: {s} (run `lh config --help`)", .{text});
}

pub fn get(allocator: std.mem.Allocator, io: Io, key: ?Key) !void {
    var cfg = try config_mod.read(allocator, io, config_mod.path);
    defer cfg.deinit(allocator);

    if (key) |k| {
        return cli.print(io, "{s}\n", .{value(cfg, k)});
    }
    for (std.enums.values(Key)) |k| try cli.print(io, "{t} = {s}\n", .{ k, value(cfg, k) });
}

fn value(cfg: config_mod.Config, key: Key) []const u8 {
    return switch (key) {
        .repository_name => cfg.repository_name,
        .version => cfg.version,
        .base_branch => cfg.base_branch,
        .require_resolved => boolText(cfg.require_resolved),
        .delete_branch_on_merge => boolText(cfg.delete_branch_on_merge),
    };
}

fn boolText(is_on: bool) []const u8 {
    return if (is_on) "true" else "false";
}

fn set(allocator: std.mem.Allocator, io: Io, key: Key, text: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const change: config_mod.Change = switch (key) {
        .version => cli.fail(io, "version is set by `lh update`", .{}),
        .repository_name => .{ .repository_name = text },
        .base_branch => .{ .base_branch = text },
        .require_resolved => .{ .require_resolved = parseBool(io, text) },
        .delete_branch_on_merge => .{ .delete_branch_on_merge = parseBool(io, text) },
    };
    if (try change.problem(arena, io)) |problem| cli.fail(io, "{s}", .{problem});
    const cfg = try change.apply(arena, io);
    try cli.print(io, "{t} = {s}\n", .{ key, value(cfg, key) });
}

fn parseBool(io: Io, text: []const u8) bool {
    return config_mod.parseBool(text) orelse cli.fail(io, "expected true or false, got: {s}", .{text});
}
