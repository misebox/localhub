//! How much room the files of a project's `.localhub/` take, for the dashboard.
//! docs/design.md, "ダッシュボード".

const std = @import("std");
const Io = std.Io;
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;

pub const Usage = struct {
    /// The files under `.localhub/`, without those under `.localhub/worktrees/`.
    localhub_bytes: u64 = 0,
    /// The files under `.localhub/worktrees/`.
    worktree_bytes: u64 = 0,
};

/// The bytes of the files under `.localhub/` of the project at `root`. It does
/// not follow links and skips what it cannot read.
pub fn ofProject(gpa: Allocator, io: Io, root: []const u8) Usage {
    var project = Io.Dir.cwd().openDir(io, root, .{}) catch return .{};
    defer project.close(io);
    var localhub = project.openDir(io, paths.localhub_dir, .{ .iterate = true }) catch return .{};
    defer localhub.close(io);
    const worktrees_name = std.fs.path.basename(paths.worktrees_dir);
    var usage: Usage = .{ .localhub_bytes = bytesOf(gpa, io, localhub, worktrees_name) };
    var worktrees = localhub.openDir(io, worktrees_name, .{ .iterate = true }) catch return usage;
    defer worktrees.close(io);
    usage.worktree_bytes = bytesOf(gpa, io, worktrees, null);
    return usage;
}

/// The bytes of the files under `dir`, without the folder `skipped` right under it.
fn bytesOf(gpa: Allocator, io: Io, dir: Io.Dir, skipped: ?[]const u8) u64 {
    var walker = dir.walkSelectively(gpa) catch return 0;
    defer walker.deinit();
    var total: u64 = 0;
    while (true) {
        // A folder it cannot read is left, and the walk goes on.
        const entry = (walker.next(io) catch continue) orelse break;
        switch (entry.kind) {
            .directory => {
                if (skipped) |name| if (entry.depth() == 1 and std.mem.eql(u8, entry.basename, name)) continue;
                walker.enter(io, entry) catch {};
            },
            .file => {
                const stat = entry.dir.statFile(io, entry.basename, .{ .follow_symlinks = false }) catch continue;
                total += stat.size;
            },
            else => {},
        }
    }
    return total;
}

const testing = std.testing;

test "it counts the worktrees apart and does not follow links" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const root = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(root);

    try testing.expectEqual(Usage{}, ofProject(testing.allocator, io, root));
    try tmp.dir.createDirPath(io, ".localhub/memory");
    try tmp.dir.createDirPath(io, ".localhub/worktrees/a/src");
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/config", .data = "abc" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/memory/patterns.jsonl", .data = "de" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/worktrees/a/src/x", .data = "12345" });
    try tmp.dir.writeFile(io, .{ .sub_path = "big", .data = "0123456789" });
    try tmp.dir.symLink(io, "../../big", ".localhub/memory/link", .{});
    try tmp.dir.symLink(io, "..", ".localhub/worktrees/a/up", .{ .is_directory = true });

    const usage = ofProject(testing.allocator, io, root);
    try testing.expectEqual(@as(u64, 5), usage.localhub_bytes);
    try testing.expectEqual(@as(u64, 5), usage.worktree_bytes);
}
