//! How much room the files of a project's `.localhub/` take, for the dashboard,
//! `lh status` and `lh run clean`. docs/design.md, "ダッシュボード".

const std = @import("std");
const Io = std.Io;
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;

pub const Usage = struct {
    /// The files under `.localhub/`, without those under `.localhub/worktrees/`
    /// and `.localhub/cache/`.
    localhub_bytes: u64 = 0,
    /// The files under `.localhub/worktrees/`.
    worktree_bytes: u64 = 0,
    /// The files under `.localhub/cache/`.
    cache_bytes: u64 = 0,
};

const worktrees_name = std.fs.path.basename(paths.worktrees_dir);
const cache_name = std.fs.path.basename(paths.cache_dir);

/// The bytes of the files under `.localhub/` of the project at `root`. It does
/// not follow links and skips what it cannot read.
pub fn ofProject(gpa: Allocator, io: Io, root: []const u8) Usage {
    var project = Io.Dir.cwd().openDir(io, root, .{}) catch return .{};
    defer project.close(io);
    var localhub = project.openDir(io, paths.localhub_dir, .{ .iterate = true }) catch return .{};
    defer localhub.close(io);
    return .{
        .localhub_bytes = bytesOf(gpa, io, localhub, &.{ worktrees_name, cache_name }),
        .worktree_bytes = bytesIn(gpa, io, localhub, worktrees_name),
        .cache_bytes = bytesIn(gpa, io, localhub, cache_name),
    };
}

/// The bytes of the files under the folder `sub_path` of `dir`; 0 if it is
/// missing or a link.
pub fn bytesIn(gpa: Allocator, io: Io, dir: Io.Dir, sub_path: []const u8) u64 {
    var sub = dir.openDir(io, sub_path, .{ .iterate = true, .follow_symlinks = false }) catch return 0;
    defer sub.close(io);
    return bytesOf(gpa, io, sub, &.{});
}

/// The bytes of the files under `dir`, without the folders `skipped` right under it.
fn bytesOf(gpa: Allocator, io: Io, dir: Io.Dir, skipped: []const []const u8) u64 {
    var walker = dir.walkSelectively(gpa) catch return 0;
    defer walker.deinit();
    var total: u64 = 0;
    walk: while (true) {
        // A folder it cannot read is left, and the walk goes on.
        const entry = (walker.next(io) catch continue) orelse break;
        switch (entry.kind) {
            .directory => {
                if (entry.depth() == 1) for (skipped) |name| if (std.mem.eql(u8, entry.basename, name)) continue :walk;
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

/// Bytes as the pages show them: "7 B", "512 KB", "3.0 MB".
pub fn fmtBytes(bytes: u64) std.fmt.Alt(u64, writeBytes) {
    return .{ .data = bytes };
}

fn writeBytes(bytes: u64, w: *Io.Writer) Io.Writer.Error!void {
    const units = [_][]const u8{ "B", "KB", "MB", "GB", "TB" };
    var value: f64 = @floatFromInt(bytes);
    var unit: usize = 0;
    // 999.5 would show as 1000.
    while (value >= 999.5 and unit < units.len - 1) : (unit += 1) value /= 1000;
    if (unit == 0 or value >= 10) return w.print("{d:.0} {s}", .{ value, units[unit] });
    try w.print("{d:.1} {s}", .{ value, units[unit] });
}

const testing = std.testing;

test fmtBytes {
    try testing.expectFmt("0 B", "{f}", .{fmtBytes(0)});
    try testing.expectFmt("7 B", "{f}", .{fmtBytes(7)});
    try testing.expectFmt("512 KB", "{f}", .{fmtBytes(512_000)});
    try testing.expectFmt("1.0 MB", "{f}", .{fmtBytes(999_600)});
    try testing.expectFmt("3.0 MB", "{f}", .{fmtBytes(3_000_103)});
    try testing.expectFmt("12 MB", "{f}", .{fmtBytes(12_345_678)});
    try testing.expectFmt("1.2 GB", "{f}", .{fmtBytes(1_230_000_000)});
}

test "it counts the worktrees and the cache apart and does not follow links" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const root = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(root);

    try testing.expectEqual(Usage{}, ofProject(testing.allocator, io, root));
    try tmp.dir.createDirPath(io, ".localhub/memory");
    try tmp.dir.createDirPath(io, ".localhub/worktrees/a/src");
    try tmp.dir.createDirPath(io, ".localhub/cache/zig");
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/config", .data = "abc" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/memory/patterns.jsonl", .data = "de" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/worktrees/a/src/x", .data = "12345" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".localhub/cache/zig/o", .data = "1234567" });
    try tmp.dir.writeFile(io, .{ .sub_path = "big", .data = "0123456789" });
    try tmp.dir.symLink(io, "../../big", ".localhub/memory/link", .{});
    try tmp.dir.symLink(io, "..", ".localhub/worktrees/a/up", .{ .is_directory = true });

    const usage = ofProject(testing.allocator, io, root);
    try testing.expectEqual(@as(u64, 5), usage.localhub_bytes);
    try testing.expectEqual(@as(u64, 5), usage.worktree_bytes);
    try testing.expectEqual(@as(u64, 7), usage.cache_bytes);
}
