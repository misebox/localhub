const std = @import("std");
const Io = std.Io;
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const edited_files_path = lh ++ "/tmp/edited-files.txt";

/// Runs as a Stop hook: errors are ignored so the hook never blocks Claude Code.
pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    _ = args;

    const branch = git.runOrFail(allocator, io, &.{ "branch", "--show-current" }) catch return;
    defer allocator.free(branch);

    // Check if on an issue branch: feature/issue-NNN-*
    const issue_id = parseIssueBranch(std.mem.trim(u8, branch, "\n\r ")) orelse return;

    const content = Io.Dir.cwd().readFileAlloc(io, edited_files_path, allocator, .limited(1 << 20)) catch return;
    defer allocator.free(content);

    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len > 0) count += 1;
    }
    if (count == 0) return;

    const issue_path = findIssueFileAny(allocator, io, issue_id) orelse return;
    defer allocator.free(issue_path);

    const msg = std.fmt.allocPrint(allocator, "\n### auto\n\n{d} files edited\n", .{count}) catch return;
    defer allocator.free(msg);
    files.append(io, issue_path, msg) catch return;

    // Clear edited-files.txt
    Io.Dir.cwd().writeFile(io, .{ .sub_path = edited_files_path, .data = "" }) catch {};
}

fn parseIssueBranch(branch: []const u8) ?[]const u8 {
    const prefix = "feature/issue-";
    if (!std.mem.startsWith(u8, branch, prefix)) return null;

    const rest = branch[prefix.len..];
    const dash_pos = std.mem.findScalar(u8, rest, '-') orelse return null;
    const id_part = rest[0..dash_pos];

    _ = std.fmt.parseInt(u32, id_part, 10) catch return null;

    return id_part;
}

fn findIssueFileAny(allocator: std.mem.Allocator, io: Io, id_str: []const u8) ?[]const u8 {
    const id_num = std.fmt.parseInt(u32, id_str, 10) catch return null;
    var id_buf: [3]u8 = undefined;
    const normalized_id = std.fmt.bufPrint(&id_buf, "{d:0>3}", .{id_num}) catch return null;

    const dirs = [_][]const u8{
        lh ++ "/issues/open",
        lh ++ "/issues/blocked",
        lh ++ "/issues/closed",
    };

    for (dirs) |dir_path| {
        var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch continue;
        defer dir.close(io);

        var iter = dir.iterate();
        while (iter.next(io) catch null) |entry| {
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
