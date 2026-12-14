const std = @import("std");
const Io = std.Io;
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const issues = @import("../lib/issues.zig");
const paths = @import("../lib/paths.zig");

const edited_files_path = paths.localhub_dir ++ "/tmp/edited-files.txt";

/// Runs as a Stop hook: errors are ignored so the hook never blocks Claude Code.
pub fn run(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    _ = args;

    const branch = git.runOrFail(allocator, io, &.{ "branch", "--show-current" }) catch return;
    defer allocator.free(branch);

    const issue_id = parseIssueBranch(std.mem.trim(u8, branch, "\n\r ")) orelse return;

    const content = Io.Dir.cwd().readFileAlloc(io, edited_files_path, allocator, .limited(1 << 20)) catch return;
    defer allocator.free(content);

    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        if (line.len > 0) count += 1;
    }
    if (count == 0) return;

    const issue_path = (issues.find(allocator, io, issue_id) catch return) orelse return;
    defer allocator.free(issue_path);

    const msg = std.fmt.allocPrint(allocator, "\n### auto\n\n{d} files edited\n", .{count}) catch return;
    defer allocator.free(msg);
    files.append(io, issue_path, msg) catch return;

    Io.Dir.cwd().writeFile(io, .{ .sub_path = edited_files_path, .data = "" }) catch {};
}

/// "feature/issue-001-slug" -> "001"
fn parseIssueBranch(branch: []const u8) ?[]const u8 {
    const prefix = "feature/issue-";
    if (!std.mem.startsWith(u8, branch, prefix)) return null;

    const rest = branch[prefix.len..];
    const id_part = rest[0 .. std.mem.findScalar(u8, rest, '-') orelse return null];
    _ = std.fmt.parseInt(u32, id_part, 10) catch return null;
    return id_part;
}

test parseIssueBranch {
    try std.testing.expectEqualStrings("001", parseIssueBranch("feature/issue-001-x") orelse return error.TestUnexpectedResult);
    try std.testing.expect(parseIssueBranch("main") == null);
    try std.testing.expect(parseIssueBranch("feature/issue-abc-x") == null);
}
