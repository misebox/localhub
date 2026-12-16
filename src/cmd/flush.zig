const std = @import("std");
const Io = std.Io;
const date = @import("../lib/date.zig");
const db_mod = @import("../lib/db.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

const edited_files_path = paths.localhub_dir ++ "/tmp/edited-files.txt";

/// Runs as a Stop hook: errors are ignored so the hook never blocks Claude Code.
pub fn run(gpa: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    _ = args;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    recordEdits(gpa, arena.allocator(), io) catch return;
}

/// Counts the files edited since the last time on the current branch's issue.
fn recordEdits(gpa: std.mem.Allocator, arena: std.mem.Allocator, io: Io) !void {
    if (!files.exists(io, db_mod.db_path)) return;
    const branch = try git.currentBranch(arena, io) orelse return;
    const edited = try files.readOptional(io, arena, edited_files_path, 1 << 20) orelse return;
    const root = try std.process.currentPathAlloc(io, arena);

    var db: db_mod.Db = try .open(gpa, db_mod.db_path);
    defer db.close();
    const issue = try db_mod.issues.findByBranch(&db, arena, branch) orelse return;
    const at = date.utcNow(io);
    try db.begin();
    errdefer db.rollback();
    var lines = std.mem.splitScalar(u8, edited, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r");
        if (line.len > 0) try db_mod.issues.recordEdit(&db, issue, relativeTo(root, line), &at);
    }
    try db.commit();
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = edited_files_path, .data = "" });
}

fn relativeTo(root: []const u8, path: []const u8) []const u8 {
    const is_inside = std.mem.startsWith(u8, path, root) and path.len > root.len and path[root.len] == '/';
    return if (is_inside) path[root.len + 1 ..] else path;
}

test relativeTo {
    try std.testing.expectEqualStrings("src/a.zig", relativeTo("/p", "/p/src/a.zig"));
    try std.testing.expectEqualStrings("/pq/b.md", relativeTo("/p", "/pq/b.md"));
}
