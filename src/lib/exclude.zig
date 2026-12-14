const std = @import("std");
const Io = std.Io;
const git = @import("git.zig");
const files = @import("files.zig");

/// The repository's info/exclude file. Unlike .gitignore, it is never committed.
pub const Exclude = struct {
    path: []u8,
    content: []u8,

    pub fn read(allocator: std.mem.Allocator, io: Io) !Exclude {
        const out = try git.runOrFail(allocator, io, &.{ "rev-parse", "--git-path", "info/exclude" });
        defer allocator.free(out);
        const path = try allocator.dupe(u8, std.mem.trim(u8, out, " \r\n"));
        errdefer allocator.free(path);
        const content = try files.readOptional(io, allocator, path, 1 << 20) orelse try allocator.dupe(u8, "");
        return .{ .path = path, .content = content };
    }

    pub fn deinit(self: Exclude, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.content);
    }

    /// Number of patterns not yet present.
    pub fn countMissing(self: Exclude, patterns: []const []const u8) usize {
        var n: usize = 0;
        for (patterns) |p| {
            if (!hasLine(self.content, p)) n += 1;
        }
        return n;
    }

    /// Append the patterns that are not yet present.
    pub fn addMissing(self: Exclude, allocator: std.mem.Allocator, io: Io, patterns: []const []const u8) !void {
        if (self.countMissing(patterns) == 0) return;

        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(allocator);
        if (self.content.len > 0 and self.content[self.content.len - 1] != '\n') try text.append(allocator, '\n');
        for (patterns) |p| {
            if (hasLine(self.content, p)) continue;
            try text.appendSlice(allocator, p);
            try text.append(allocator, '\n');
        }

        if (std.fs.path.dirname(self.path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
        try files.appendOrCreate(io, self.path, text.items);
    }
};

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
