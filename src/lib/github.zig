//! Pull requests on GitHub, through the `gh` command and the person's login.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const PullRequest = struct {
    base_branch: []const u8,
    branch: []const u8,
    title: []const u8,
    body: []const u8,
};

pub const Result = union(enum) {
    url: []const u8,
    /// What gh printed on stderr, or why it printed no URL.
    failure: []const u8,
};

/// Runs `gh pr create` in the current directory, with the body on stdin. The
/// branch must be pushed already. error.FileNotFound: gh is not installed.
pub fn create(arena: Allocator, io: Io, pull: PullRequest) !Result {
    var child = try std.process.spawn(io, .{
        .argv = &.{ "gh", "pr", "create", "--base", pull.base_branch, "--head", pull.branch, "--title", pull.title, "--body-file", "-" },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io);
    if (child.stdin) |stdin| {
        // gh may end before it reads; its stderr says why.
        stdin.writeStreamingAll(io, pull.body) catch {};
        stdin.close(io);
        child.stdin = null;
    }
    const stdout = child.stdout orelse unreachable;
    const stderr = child.stderr orelse unreachable;
    var buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var reader: Io.File.MultiReader = undefined;
    reader.init(arena, io, buffer.toStreams(), &.{ stdout, stderr });
    defer reader.deinit();
    while (reader.fill(64, .none)) |_| {} else |err| switch (err) {
        error.EndOfStream => {},
        else => |e| return e,
    }
    try reader.checkAnyError();
    const term = try child.wait(io);
    const out = try reader.toOwnedSlice(0);
    const err_text = std.mem.trim(u8, try reader.toOwnedSlice(1), " \r\n");
    const is_success = switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!is_success) return .{ .failure = if (err_text.len > 0) err_text else "gh pr create failed" };
    return if (parseUrl(out)) |url| .{ .url = url } else .{ .failure = "gh pr create printed no URL" };
}

/// The URL that `gh pr create` prints as its last line.
pub fn parseUrl(stdout: []const u8) ?[]const u8 {
    var lines = std.mem.splitBackwardsScalar(u8, stdout, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        if (trimmed.len == 0) continue;
        return if (std.mem.startsWith(u8, trimmed, "https://") or std.mem.startsWith(u8, trimmed, "http://")) trimmed else null;
    }
    return null;
}

test parseUrl {
    try std.testing.expectEqualStrings("https://github.com/o/r/pull/12", parseUrl("https://github.com/o/r/pull/12\n") orelse "");
    try std.testing.expectEqualStrings("https://github.com/o/r/pull/3", parseUrl("Creating pull request\n\nhttps://github.com/o/r/pull/3\r\n\n") orelse "");
    try std.testing.expectEqual(null, parseUrl(""));
    try std.testing.expectEqual(null, parseUrl("done\n"));
}
