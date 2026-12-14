const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");

pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try cli.write(io,
            \\Usage: lh safe-rm <path> [<path>...]
            \\
            \\Safely delete files/directories within the current project.
            \\  - /tmp paths are always allowed
            \\  - Paths under cwd are allowed
            \\  - Paths outside cwd are rejected
            \\
        );
        return;
    }

    const cwd_real = std.process.currentPathAlloc(io, allocator) catch |err|
        cli.fail(io, "safe-rm: failed to resolve cwd: {s}", .{@errorName(err)});
    defer allocator.free(cwd_real);

    for (args) |arg| {
        processPath(allocator, io, cwd_real, arg);
    }
}

fn processPath(allocator: std.mem.Allocator, io: Io, cwd_real: []const u8, path: []const u8) void {
    // /tmp paths are always allowed
    if (std.mem.startsWith(u8, path, "/tmp/") or std.mem.eql(u8, path, "/tmp")) {
        doDelete(io, path);
        return;
    }

    // Resolve realpath to check if under cwd
    const real = Io.Dir.cwd().realPathFileAlloc(io, path, allocator) catch |err| {
        printErr(io, "skip: {s} ({s})\n", .{ path, @errorName(err) });
        return;
    };
    defer allocator.free(real);

    if (!isUnderDir(real, cwd_real)) {
        printErr(io, "deny: {s} (outside project directory)\n", .{path});
        return;
    }

    doDelete(io, path);
}

fn isUnderDir(path: []const u8, dir: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    // Exact match (deleting cwd itself) is not allowed
    if (path.len == dir.len) return false;
    // Must have separator after dir prefix
    return path[dir.len] == '/';
}

fn doDelete(io: Io, path: []const u8) void {
    Io.Dir.cwd().deleteTree(io, path) catch |err| {
        printErr(io, "error: {s} ({s})\n", .{ path, @errorName(err) });
        return;
    };
    cli.print(io, "deleted: {s}\n", .{path}) catch {};
}

fn printErr(io: Io, comptime fmt: []const u8, args: anytype) void {
    cli.printErr(io, "[lh safe-rm] " ++ fmt, args);
}
