const std = @import("std");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const edited_files_path = lh ++ "/tmp/edited-files.txt";

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = allocator;

    if (args.len == 0) {
        try std.fs.File.stdout().writeAll(
            \\Usage: lh track <filepath>
            \\
            \\Record that a file was edited in this session.
            \\
        );
        return;
    }

    const filepath: []const u8 = args[0];
    if (filepath.len == 0) return;

    // Append filepath to edited-files.txt (errors silently ignored)
    const file = std.fs.cwd().openFile(edited_files_path, .{ .mode = .read_write }) catch
        std.fs.cwd().createFile(edited_files_path, .{}) catch return;
    defer file.close();

    file.seekFromEnd(0) catch return;
    file.writeAll(filepath) catch return;
    file.writeAll("\n") catch return;
}
