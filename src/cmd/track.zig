const std = @import("std");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const edited_files_path = lh ++ "/tmp/edited-files.txt";

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    // Get filepath from arg or stdin JSON
    const filepath: []const u8 = if (args.len > 0)
        args[0]
    else
        readFilePathFromStdin(allocator) catch return;

    defer if (args.len == 0) allocator.free(filepath);

    if (filepath.len == 0) return;

    // Append filepath to edited-files.txt (errors silently ignored)
    const file = std.fs.cwd().openFile(edited_files_path, .{ .mode = .read_write }) catch
        std.fs.cwd().createFile(edited_files_path, .{}) catch return;
    defer file.close();

    file.seekFromEnd(0) catch return;
    file.writeAll(filepath) catch return;
    file.writeAll("\n") catch return;
}

/// Read tool_input.file_path from stdin JSON (PostToolUse hook input)
fn readFilePathFromStdin(allocator: std.mem.Allocator) ![]const u8 {
    const stdin = std.fs.File.stdin();
    const input = try stdin.readToEndAlloc(allocator, 65536);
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
