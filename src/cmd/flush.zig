const std = @import("std");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const edited_files_path = lh ++ "/tmp/edited-files.txt";

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = args;

    // Get current branch
    const branch = git.runOrFail(allocator, &.{ "branch", "--show-current" }) catch return;
    defer allocator.free(branch);

    const trimmed = std.mem.trim(u8, branch, "\n\r ");

    // Check if on an issue branch: feature/issue-NNN-*
    const issue_id = parseIssueBranch(trimmed) orelse return;

    // Read edited files
    const content = std.fs.cwd().readFileAlloc(allocator, edited_files_path, 65536) catch return;
    defer allocator.free(content);

    if (content.len == 0) return;

    // Count files
    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len > 0) count += 1;
    }

    if (count == 0) return;

    // Build comment message
    const msg = std.fmt.allocPrint(allocator, "{d} files edited", .{count}) catch return;
    defer allocator.free(msg);

    // Find issue file and append comment
    const issue_path = findIssueFileAny(allocator, issue_id) orelse return;
    defer allocator.free(issue_path);

    const file = std.fs.cwd().openFile(issue_path, .{ .mode = .read_write }) catch return;
    defer file.close();

    file.seekFromEnd(0) catch return;

    var buf: [1024]u8 = undefined;
    var w = file.writer(&buf);
    w.interface.print("\n### auto\n\n{s}\n", .{msg}) catch return;
    w.interface.flush() catch return;

    // Clear edited-files.txt
    std.fs.cwd().writeFile(.{ .sub_path = edited_files_path, .data = "" }) catch {};
}

fn parseIssueBranch(branch: []const u8) ?[]const u8 {
    const prefix = "feature/issue-";
    if (!std.mem.startsWith(u8, branch, prefix)) return null;

    const rest = branch[prefix.len..];
    const dash_pos = std.mem.indexOfScalar(u8, rest, '-') orelse return null;
    const id_part = rest[0..dash_pos];

    _ = std.fmt.parseInt(u32, id_part, 10) catch return null;

    return id_part;
}

fn findIssueFileAny(allocator: std.mem.Allocator, id_str: []const u8) ?[]const u8 {
    const id_num = std.fmt.parseInt(u32, id_str, 10) catch return null;
    var id_buf: [3]u8 = undefined;
    const normalized_id = std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num}) catch return null;

    const dirs = [_][]const u8{
        lh ++ "/issues/open",
        lh ++ "/issues/blocked",
        lh ++ "/issues/closed",
    };

    for (dirs) |dir_path| {
        var dir = std.fs.cwd().openDir(dir_path, .{ .iterate = true }) catch continue;
        defer dir.close();

        var iter = dir.iterate();
        while (iter.next() catch null) |entry| {
            if (entry.kind != .file) continue;
            if (std.mem.startsWith(u8, entry.name, normalized_id) and
                entry.name.len > normalized_id.len and
                entry.name[normalized_id.len] == '-')
            {
                return std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name }) catch null;
            }
        }
    }

    return null;
}
