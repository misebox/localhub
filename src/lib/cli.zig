const std = @import("std");
const Io = std.Io;

/// Write bytes to stdout.
pub fn write(io: Io, bytes: []const u8) !void {
    try Io.File.stdout().writeStreamingAll(io, bytes);
}

/// Buffered stdout writer. Streaming mode: positional writes would
/// overwrite earlier output when stdout is redirected to a file.
pub fn stdoutWriter(io: Io, buf: []u8) Io.File.Writer {
    return Io.File.stdout().writerStreaming(io, buf);
}

/// Print formatted text to stdout.
pub fn print(io: Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w = stdoutWriter(io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

/// One line of what a setup command does to a file: "  create     path (note)".
pub fn report(io: Io, action: []const u8, path: []const u8, note: []const u8) !void {
    if (note.len == 0) return print(io, "  {s: <10} {s}\n", .{ action, path });
    try print(io, "  {s: <10} {s} ({s})\n", .{ action, path, note });
}

/// Print formatted text to stderr, ignoring write errors.
pub fn printErr(io: Io, comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    var w = Io.File.stderr().writerStreaming(io, &buf);
    w.interface.print(fmt, args) catch {};
    w.interface.flush() catch {};
}

/// Print "[lh] warning: ..." to stderr and continue.
pub fn warn(io: Io, comptime fmt: []const u8, args: anytype) void {
    printErr(io, "[lh] warning: " ++ fmt ++ "\n", args);
}

/// Whether the reader of stdout has gone, as when `lh ... | head` has read enough.
pub fn isStdoutClosed() bool {
    const posix = std.posix;
    var fds = [_]posix.pollfd{.{ .fd = posix.STDOUT_FILENO, .events = posix.POLL.OUT, .revents = 0 }};
    _ = posix.poll(&fds, 0) catch return false;
    return fds[0].revents & (posix.POLL.ERR | posix.POLL.HUP) != 0;
}

/// Print "[lh] error: ..." to stderr and exit with status 1.
pub fn fail(io: Io, comptime fmt: []const u8, args: anytype) noreturn {
    printErr(io, "[lh] error: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}
