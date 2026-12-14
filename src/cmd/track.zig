const std = @import("std");
const Io = std.Io;
const files = @import("../lib/files.zig");
const paths = @import("../lib/paths.zig");

const edited_files_path = paths.localhub_dir ++ "/tmp/edited-files.txt";

/// Runs as a PostToolUse hook: errors are ignored so the hook never blocks Claude Code.
pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    const filepath: []const u8 = if (args.len > 0)
        args[0]
    else
        readFilePathFromStdin(allocator, io) catch return;
    defer if (args.len == 0) allocator.free(filepath);

    if (filepath.len == 0) return;

    const line = std.mem.concat(allocator, u8, &.{ filepath, "\n" }) catch return;
    defer allocator.free(line);
    files.appendOrCreate(io, edited_files_path, line) catch return;
}

/// Read tool_input.file_path from stdin JSON (PostToolUse hook input)
fn readFilePathFromStdin(allocator: std.mem.Allocator, io: Io) ![]const u8 {
    var buf: [4096]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &buf);
    const input = try reader.interface.allocRemaining(allocator, .limited(1 << 20));
    defer allocator.free(input);

    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, input, .{});
    defer parsed.deinit();

    if (parsed.value != .object) return error.InvalidInput;

    const tool_input = parsed.value.object.get("tool_input") orelse return error.InvalidInput;
    if (tool_input != .object) return error.InvalidInput;

    const file_path = tool_input.object.get("file_path") orelse return error.InvalidInput;
    if (file_path != .string) return error.InvalidInput;

    return try allocator.dupe(u8, file_path.string);
}
