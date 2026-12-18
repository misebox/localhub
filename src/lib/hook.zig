//! What the Claude Code hooks share: their input, and the project they work on.

const std = @import("std");
const Io = std.Io;
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;

const max_input = 64 << 20;

/// The hook JSON from stdin; empty from a terminal or when it cannot be read.
pub fn readInput(arena: Allocator, io: Io) []const u8 {
    const stdin = Io.File.stdin();
    if (stdin.isTty(io) catch true) return "";
    var buffer: [4096]u8 = undefined;
    var reader = stdin.readerStreaming(io, &buffer);
    return reader.interface.allocRemaining(arena, .limited(max_input)) catch "";
}

/// Enters the project found upward from the `cwd` of the input, or from the
/// current directory if the input has none. False outside a localhub project.
pub fn enterProject(arena: Allocator, io: Io, input: []const u8) !bool {
    const start = cwdOf(arena, input) orelse try std.process.currentPathAlloc(io, arena);
    return paths.enterProjectRootFrom(arena, io, start);
}

fn cwdOf(arena: Allocator, input: []const u8) ?[]const u8 {
    const Input = struct { cwd: ?[]const u8 = null };
    const parsed = std.json.parseFromSliceLeaky(Input, arena, input, .{ .ignore_unknown_fields = true }) catch return null;
    const cwd = parsed.cwd orelse return null;
    return if (std.fs.path.isAbsolute(cwd)) cwd else null;
}

test cwdOf {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("/p/src", cwdOf(arena, "{\"session_id\":\"s\",\"cwd\":\"/p/src\"}") orelse return error.TestUnexpectedResult);
    try std.testing.expect(cwdOf(arena, "{\"cwd\":\"rel\"}") == null);
    try std.testing.expect(cwdOf(arena, "not json") == null);
    try std.testing.expect(cwdOf(arena, "{}") == null);
}
