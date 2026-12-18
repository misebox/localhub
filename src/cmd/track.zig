const std = @import("std");
const Io = std.Io;
const files = @import("../lib/files.zig");
const paths = @import("../lib/paths.zig");

const edited_files_path = paths.localhub_dir ++ "/tmp/edited-files.txt";

/// Runs as a PostToolUse hook: errors are ignored so the hook never blocks Claude Code.
pub fn run(arena: std.mem.Allocator, io: Io, args: []const [:0]const u8, input: []const u8) void {
    const filepath: []const u8 = if (args.len > 0) args[0] else filePathOf(arena, input) orelse return;
    if (filepath.len == 0) return;
    const line = std.mem.concat(arena, u8, &.{ filepath, "\n" }) catch return;
    files.appendOrCreate(io, edited_files_path, line) catch return;
}

/// tool_input.file_path of the PostToolUse hook input.
fn filePathOf(arena: std.mem.Allocator, input: []const u8) ?[]const u8 {
    const Input = struct { tool_input: struct { file_path: []const u8 } };
    const parsed = std.json.parseFromSliceLeaky(Input, arena, input, .{ .ignore_unknown_fields = true }) catch return null;
    return parsed.tool_input.file_path;
}
