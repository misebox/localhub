const std = @import("std");
const Io = std.Io;
const git = @import("git.zig");
const files = @import("files.zig");

/// Add patterns to the repository's info/exclude, skipping ones already present.
/// Unlike .gitignore, info/exclude is never committed.
pub fn add(allocator: std.mem.Allocator, io: Io, patterns: []const []const u8) !void {
    const out = try git.runOrFail(allocator, io, &.{ "rev-parse", "--git-path", "info/exclude" });
    defer allocator.free(out);
    const path = std.mem.trim(u8, out, " \r\n");

    if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);

    const existing = try files.readOptional(io, allocator, path, 1 << 20) orelse try allocator.dupe(u8, "");
    defer allocator.free(existing);

    var missing: std.ArrayList(u8) = .empty;
    defer missing.deinit(allocator);
    if (existing.len > 0 and existing[existing.len - 1] != '\n') try missing.append(allocator, '\n');
    const prefix_len = missing.items.len;
    for (patterns) |pattern| {
        if (hasLine(existing, pattern)) continue;
        try missing.appendSlice(allocator, pattern);
        try missing.append(allocator, '\n');
    }
    if (missing.items.len == prefix_len) return;

    try files.appendOrCreate(io, path, missing.items);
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
