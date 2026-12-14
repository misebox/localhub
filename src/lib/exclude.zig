const std = @import("std");
const git = @import("git.zig");

/// Add patterns to the repository's info/exclude, skipping ones already present.
/// Unlike .gitignore, info/exclude is never committed.
pub fn add(allocator: std.mem.Allocator, patterns: []const []const u8) !void {
    const out = try git.runOrFail(allocator, &.{ "rev-parse", "--git-path", "info/exclude" });
    defer allocator.free(out);
    const path = std.mem.trim(u8, out, " \r\n");

    if (std.fs.path.dirname(path)) |dir| try std.fs.cwd().makePath(dir);

    const existing = std.fs.cwd().readFileAlloc(allocator, path, 1 << 20) catch |err| switch (err) {
        error.FileNotFound => try allocator.dupe(u8, ""),
        else => return err,
    };
    defer allocator.free(existing);

    var missing: std.ArrayListUnmanaged(u8) = .empty;
    defer missing.deinit(allocator);
    for (patterns) |pattern| {
        if (hasLine(existing, pattern)) continue;
        try missing.appendSlice(allocator, pattern);
        try missing.append(allocator, '\n');
    }
    if (missing.items.len == 0) return;

    const file = try std.fs.cwd().createFile(path, .{ .truncate = false });
    defer file.close();
    try file.seekFromEnd(0);
    if (existing.len > 0 and existing[existing.len - 1] != '\n') try file.writeAll("\n");
    try file.writeAll(missing.items);
}

fn hasLine(text: []const u8, line: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (std.mem.eql(u8, std.mem.trim(u8, l, " \r"), line)) return true;
    }
    return false;
}

test hasLine {
    try std.testing.expect(hasLine("a\n/.localhub/\n", "/.localhub/"));
    try std.testing.expect(!hasLine("/.localhub/x\n", "/.localhub/"));
}
