const std = @import("std");
const Io = std.Io;
const paths = @import("paths.zig");

pub const GitResult = struct {
    stdout: []const u8,
    stderr: []const u8,
    exit_code: u8,

    pub fn deinit(self: *GitResult, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }

    pub fn success(self: GitResult) bool {
        return self.exit_code == 0;
    }
};

/// Run a git command and capture output. git runs in paths.git_dir: the
/// directory lh was started in, not the project root lh changes to, so in a
/// git worktree (for example one agent of several) branches and diffs are
/// that worktree's, while .localhub/ is shared with the main checkout. Paths
/// with non-ASCII letters are printed as they are.
pub fn run(allocator: std.mem.Allocator, io: Io, args: []const []const u8) !GitResult {
    return runIn(allocator, io, paths.git_dir, args);
}

/// Like `run`, in the directory `dir`.
pub fn runIn(allocator: std.mem.Allocator, io: Io, dir: []const u8, args: []const []const u8) !GitResult {
    return spawn(allocator, io, dir, &.{ "git", "-c", "core.quotePath=false" }, args);
}

/// Like `run`, with another index file. `index_path` is absolute.
pub fn runWithIndex(allocator: std.mem.Allocator, io: Io, index_path: []const u8, args: []const []const u8) !GitResult {
    const variable = try std.fmt.allocPrint(allocator, "GIT_INDEX_FILE={s}", .{index_path});
    defer allocator.free(variable);
    return spawn(allocator, io, paths.git_dir, &.{ "env", variable, "git" }, args);
}

fn spawn(allocator: std.mem.Allocator, io: Io, dir: []const u8, program: []const []const u8, args: []const []const u8) !GitResult {
    const argv = try std.mem.concat(allocator, []const u8, &.{ program, args });
    defer allocator.free(argv);

    const result = try std.process.run(allocator, io, .{ .argv = argv, .cwd = .{ .path = dir } });

    const exit_code: u8 = switch (result.term) {
        .exited => |code| code,
        else => 1,
    };

    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .exit_code = exit_code,
    };
}

/// Run git and return stdout, or error if command fails.
pub fn runOrFail(allocator: std.mem.Allocator, io: Io, args: []const []const u8) ![]const u8 {
    var result = try run(allocator, io, args);
    if (!result.success()) {
        result.deinit(allocator);
        return error.GitCommandFailed;
    }
    allocator.free(result.stderr);
    return result.stdout;
}

/// Whether `name` is a valid branch name (also rejects names starting with '-').
pub fn isValidBranchName(allocator: std.mem.Allocator, io: Io, name: []const u8) !bool {
    var result = try run(allocator, io, &.{ "check-ref-format", "--branch", name });
    defer result.deinit(allocator);
    return result.success();
}

/// Whether the branch `name` exists and points to a commit.
pub fn branchExists(allocator: std.mem.Allocator, io: Io, name: []const u8) !bool {
    const ref = try std.fmt.allocPrint(allocator, "refs/heads/{s}", .{name});
    defer allocator.free(ref);
    var result = try run(allocator, io, &.{ "rev-parse", "--verify", "--quiet", ref });
    defer result.deinit(allocator);
    return result.success();
}

/// Whether tracked files have staged or unstaged changes.
pub fn hasTrackedChanges(allocator: std.mem.Allocator, io: Io) !bool {
    const out = try runOrFail(allocator, io, &.{ "status", "--porcelain", "--untracked-files=no" });
    defer allocator.free(out);
    return out.len > 0;
}

/// Path of the worktree that has `branch` checked out, or null. Caller owns the result.
pub fn worktreeOf(allocator: std.mem.Allocator, io: Io, branch: []const u8) !?[]u8 {
    const out = runOrFail(allocator, io, &.{ "worktree", "list", "--porcelain" }) catch return null;
    defer allocator.free(out);
    const ref = try std.fmt.allocPrint(allocator, "branch refs/heads/{s}", .{branch});
    defer allocator.free(ref);
    var current: []const u8 = "";
    var lines = std.mem.splitScalar(u8, out, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "worktree ")) current = line["worktree ".len..];
        if (std.mem.eql(u8, line, ref)) return try allocator.dupe(u8, current);
    }
    return null;
}

/// Name of the checked-out branch, or null on a detached HEAD. Caller owns the result.
pub fn currentBranch(allocator: std.mem.Allocator, io: Io) !?[]u8 {
    const out = try runOrFail(allocator, io, &.{ "branch", "--show-current" });
    defer allocator.free(out);
    const name = std.mem.trim(u8, out, " \r\n");
    if (name.len == 0) return null;
    return try allocator.dupe(u8, name);
}
