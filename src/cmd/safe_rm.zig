const std = @import("std");

const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len == 0) {
        try out_file().writeAll(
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

    const cwd_real = std.fs.cwd().realpathAlloc(allocator, ".") catch |err| {
        try printErr("failed to resolve cwd: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    defer allocator.free(cwd_real);

    for (args) |arg| {
        const path: []const u8 = arg;
        processPath(allocator, cwd_real, path);
    }
}

fn processPath(allocator: std.mem.Allocator, cwd_real: []const u8, path: []const u8) void {
    // /tmp paths are always allowed
    if (std.mem.startsWith(u8, path, "/tmp/") or std.mem.eql(u8, path, "/tmp")) {
        doDelete(path);
        return;
    }

    // Resolve realpath to check if under cwd
    const real = std.fs.cwd().realpathAlloc(allocator, path) catch |err| {
        printErr("skip: {s} ({s})\n", .{ path, @errorName(err) }) catch {};
        return;
    };
    defer allocator.free(real);

    // Must be under cwd
    if (!isUnderDir(real, cwd_real)) {
        printErr("deny: {s} (outside project directory)\n", .{path}) catch {};
        return;
    }

    doDelete(path);
}

fn isUnderDir(path: []const u8, dir: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    // Exact match (deleting cwd itself) is not allowed
    if (path.len == dir.len) return false;
    // Must have separator after dir prefix
    return path[dir.len] == '/';
}

fn doDelete(path: []const u8) void {
    // Try as directory tree first
    std.fs.cwd().deleteTree(path) catch |err| {
        printErr("error: {s} ({s})\n", .{ path, @errorName(err) }) catch {};
        return;
    };
    out_file().writeAll("deleted: ") catch {};
    out_file().writeAll(path) catch {};
    out_file().writeAll("\n") catch {};
}

fn printErr(comptime fmt: []const u8, args: anytype) !void {
    var buf: [512]u8 = undefined;
    var w = err_file().writer(&buf);
    try w.interface.print("[lh safe-rm] " ++ fmt, args);
    try w.interface.flush();
}
