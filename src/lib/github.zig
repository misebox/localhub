//! Pull requests on GitHub, through the `gh` command and the person's login.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const PullRequest = struct {
    base_branch: []const u8,
    branch: []const u8,
    title: []const u8,
    body: []const u8,
    is_draft: bool,
};

pub const Result = union(enum) {
    url: []const u8,
    /// What gh printed on stderr, or why it printed no URL.
    failure: []const u8,
};

/// Runs `gh pr create` in the current directory, with the body on stdin, and
/// `--draft` for a draft. The branch must be pushed already. error.FileNotFound: gh is not installed.
pub fn create(arena: Allocator, io: Io, pull: PullRequest) !Result {
    const argv = [_][]const u8{ "gh", "pr", "create", "--base", pull.base_branch, "--head", pull.branch, "--title", pull.title, "--body-file", "-", "--draft" };
    const output = try run(arena, io, if (pull.is_draft) &argv else argv[0 .. argv.len - 1], pull.body);
    if (!output.is_success) return .{ .failure = if (output.stderr.len > 0) output.stderr else "gh pr create failed" };
    return if (parseUrl(output.stdout)) |url| .{ .url = url } else .{ .failure = "gh pr create printed no URL" };
}

pub const State = enum { OPEN, CLOSED, MERGED };

/// A pull request as `gh pr view --json state,mergeCommit` gives it.
pub const Pull = struct {
    state: State,
    /// Set when it was merged.
    merge_commit: ?[]const u8,
};

pub const ViewResult = union(enum) {
    pull: Pull,
    /// What gh printed on stderr, or why its answer was not understood.
    failure: []const u8,
};

/// Asks GitHub for the state of the pull request at `url`. error.FileNotFound: gh
/// is not installed.
pub fn view(arena: Allocator, io: Io, url: []const u8) !ViewResult {
    const output = try run(arena, io, &.{ "gh", "pr", "view", url, "--json", "state,mergeCommit" }, null);
    if (!output.is_success) return .{ .failure = if (output.stderr.len > 0) output.stderr else "gh pr view failed" };
    return if (parsePull(arena, output.stdout)) |pull| .{ .pull = pull } else .{ .failure = "gh pr view gave an answer lh does not know" };
}

pub fn parsePull(arena: Allocator, json: []const u8) ?Pull {
    const Answer = struct { state: State, mergeCommit: ?struct { oid: []const u8 } = null };
    const answer = std.json.parseFromSliceLeaky(Answer, arena, json, .{ .ignore_unknown_fields = true }) catch return null;
    return .{ .state = answer.state, .merge_commit = if (answer.mergeCommit) |commit| commit.oid else null };
}

test parsePull {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const merged = parsePull(a, "{\"mergeCommit\":{\"oid\":\"abc123\"},\"state\":\"MERGED\"}\n") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(.MERGED, merged.state);
    try std.testing.expectEqualStrings("abc123", merged.merge_commit orelse "");
    const open = parsePull(a, "{\"mergeCommit\":null,\"state\":\"OPEN\"}") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(.OPEN, open.state);
    try std.testing.expectEqual(null, open.merge_commit);
    try std.testing.expectEqual(null, parsePull(a, "{\"state\":\"DRAFT\"}"));
    try std.testing.expectEqual(null, parsePull(a, "not json"));
}

const Output = struct { stdout: []const u8, stderr: []const u8, is_success: bool };

/// Runs gh with `input` on stdin, or none. stderr comes trimmed.
fn run(arena: Allocator, io: Io, argv: []const []const u8, input: ?[]const u8) !Output {
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .stdin = if (input == null) .ignore else .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io);
    if (child.stdin) |stdin| {
        // gh may end before it reads; its stderr says why.
        stdin.writeStreamingAll(io, input orelse "") catch {};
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
    return .{
        .stdout = try reader.toOwnedSlice(0),
        .stderr = std.mem.trim(u8, try reader.toOwnedSlice(1), " \r\n"),
        .is_success = switch (term) {
            .exited => |code| code == 0,
            else => false,
        },
    };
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
