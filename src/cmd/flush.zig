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

    const branch_name = std.mem.trim(u8, branch, "\n\r ");
    if (branch_name.len == 0) return;

    // feature/issue-001-... names its issue; a branch attached with
    // `lh issue link` is found through the issue's "branch:" field.
    const issue_path = (if (parseIssueBranch(branch_name)) |issue_id|
        issues.find(allocator, io, issue_id) catch return
    else
        issues.findByBranch(allocator, io, branch_name) catch return) orelse return;
    defer allocator.free(issue_path);

    const content = Io.Dir.cwd().readFileAlloc(io, edited_files_path, allocator, .limited(1 << 20)) catch return;
    defer allocator.free(content);

    const root = std.process.currentPathAlloc(io, allocator) catch return;
    defer allocator.free(root);

    const msg = summarize(allocator, content, root) catch return orelse return;
    defer allocator.free(msg);

    files.append(io, issue_path, msg) catch return;

    Io.Dir.cwd().writeFile(io, .{ .sub_path = edited_files_path, .data = "" }) catch {};
}

/// Comment listing each edited file once, relative to the project root.
/// Returns null if no file was edited. Caller owns the result.
fn summarize(allocator: std.mem.Allocator, edited: []const u8, root: []const u8) !?[]u8 {
    var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer seen.deinit(allocator);

    var lines = std.mem.splitScalar(u8, edited, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len == 0) continue;
        const rel = if (std.mem.startsWith(u8, line, root) and line.len > root.len and line[root.len] == '/')
            line[root.len + 1 ..]
        else
            line;
        try seen.put(allocator, rel, {});
    }
    if (seen.count() == 0) return null;

    var msg: std.ArrayList(u8) = .empty;
    errdefer msg.deinit(allocator);
    try msg.print(allocator, "\n### auto\n\nEdited {d} file{s}:\n", .{ seen.count(), if (seen.count() == 1) "" else "s" });
    for (seen.keys()) |path| try msg.print(allocator, "- {s}\n", .{path});
    return try msg.toOwnedSlice(allocator);
}

test summarize {
    const a = std.testing.allocator;
    const msg = try summarize(a, "/p/src/a.zig\n/p/src/a.zig\n/other/b.md\n\n", "/p") orelse return error.TestUnexpectedResult;
    defer a.free(msg);
    try std.testing.expectEqualStrings("\n### auto\n\nEdited 2 files:\n- src/a.zig\n- /other/b.md\n", msg);
    try std.testing.expect(try summarize(a, "\n", "/p") == null);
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
