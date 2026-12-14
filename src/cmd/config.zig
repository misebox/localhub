const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const lock_mod = @import("../lib/lock.zig");

pub const usage =
    \\Usage: lh config get [<key>]
    \\       lh config set <key> <value>
    \\
    \\Show or change .localhub/config.
    \\
    \\Keys:
    \\  base_branch      Branch `lh issue start` and `lh review start` use as the
    \\                   base. Must be an existing branch; "" uses main or master
    \\  repository_name  Name shown by `lh status`
    \\  next_issue_id    Id of the next issue (a positive number)
    \\  next_review_id   Id of the next review (a positive number)
    \\  version          lh version that wrote the files (read-only; `lh update` sets it)
    \\
;

const Key = enum { repository_name, version, base_branch, next_issue_id, next_review_id };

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

fn get(allocator: std.mem.Allocator, io: Io, key: ?Key) !void {
    var cfg = try config_mod.read(allocator, io, config_mod.path);
    defer cfg.deinit(allocator);

    if (key) |k| {
        var buf: [16]u8 = undefined;
        return cli.print(io, "{s}\n", .{value(cfg, k, &buf)});
    }
    for (std.enums.values(Key)) |k| {
        var buf: [16]u8 = undefined;
        try cli.print(io, "{s} = {s}\n", .{ @tagName(k), value(cfg, k, &buf) });
    }
}

fn value(cfg: config_mod.Config, key: Key, buf: *[16]u8) []const u8 {
    return switch (key) {
        .repository_name => cfg.repository_name,
        .version => cfg.version,
        .base_branch => cfg.base_branch,
        .next_issue_id => std.fmt.bufPrint(buf, "{d}", .{cfg.next_issue_id}) catch unreachable, // u32 fits
        .next_review_id => std.fmt.bufPrint(buf, "{d}", .{cfg.next_review_id}) catch unreachable,
    };
}

fn set(allocator: std.mem.Allocator, io: Io, key: Key, text: []const u8) !void {
    // Check the value before taking the lock.
    switch (key) {
        .version => cli.fail(io, "version is set by `lh update`", .{}),
        .base_branch => if (text.len > 0 and
            (!try git.isValidBranchName(allocator, io, text) or !try git.branchExists(allocator, io, text)))
        {
            cli.fail(io, "branch {s} does not exist", .{text});
        },
        .repository_name => if (std.mem.indexOfAny(u8, text, "\r\n") != null) {
            cli.fail(io, "repository_name must be one line", .{});
        },
        .next_issue_id, .next_review_id => _ = parseId(io, text),
    }

    var lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer lk.release();
    var cfg = try config_mod.read(allocator, io, config_mod.path);
    defer cfg.deinit(allocator);

    switch (key) {
        .version => unreachable, // refused above
        .base_branch => try config_mod.replace(allocator, &cfg.base_branch, text),
        .repository_name => try config_mod.replace(allocator, &cfg.repository_name, text),
        .next_issue_id => cfg.next_issue_id = parseId(io, text),
        .next_review_id => cfg.next_review_id = parseId(io, text),
    }
    try config_mod.write(io, config_mod.path, cfg);

    var buf: [16]u8 = undefined;
    try cli.print(io, "{s} = {s}\n", .{ @tagName(key), value(cfg, key, &buf) });
}

fn parseId(io: Io, text: []const u8) u32 {
    const id = std.fmt.parseInt(u32, text, 10) catch 0;
    if (id == 0) cli.fail(io, "expected a positive number, got: {s}", .{text});
    return id;
}
