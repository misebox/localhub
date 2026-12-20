//! What proposals need from git: their commits, conflicts, merge and branch.

const std = @import("std");
const Io = std.Io;
const commits_mod = @import("commits.zig");
const diff_mod = @import("diff.zig");
const git = @import("git.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;

/// The newest commit of a branch, or null if there is no such branch.
pub fn tip(arena: Allocator, io: Io, branch: []const u8) !?[]const u8 {
    return revParse(arena, io, try std.fmt.allocPrint(arena, "refs/heads/{s}", .{branch}));
}

fn revParse(arena: Allocator, io: Io, ref: []const u8) !?[]const u8 {
    const result = try git.run(arena, io, &.{ "rev-parse", "--verify", "--quiet", ref });
    return if (result.success()) trim(result.stdout) else null;
}

fn trim(output: []const u8) []const u8 {
    return std.mem.trim(u8, output, " \r\n");
}

/// Where the history of `head` left that of `base`, or null if they share none.
pub fn mergeBase(arena: Allocator, io: Io, base: []const u8, head: []const u8) !?[]const u8 {
    const result = try git.run(arena, io, &.{ "merge-base", base, head });
    return if (result.success()) trim(result.stdout) else null;
}

/// Keeps git from deleting a commit of a proposal, whatever happens to its branch.
pub fn keepCommit(arena: Allocator, io: Io, proposal: u32, commit: []const u8) !void {
    const ref = try std.fmt.allocPrint(arena, "refs/lh/{d}/{s}", .{ proposal, commit });
    _ = try git.runOrFail(arena, io, &.{ "update-ref", ref, commit });
}

pub const Commit = struct {
    info: commits_mod.Commit,
    /// Whether a rebase or an amend took it out of the branch.
    is_replaced: bool,
};

/// The commits of a proposal from `base` to `head`, oldest first. Those that were
/// replaced are where their time puts them.
pub fn listCommits(arena: Allocator, io: Io, proposal: u32, base: []const u8, head: []const u8) ![]Commit {
    const in_branch = try commits_mod.log(arena, io, &.{ "--topo-order", head, "--not", base }, &.{});
    const kept = try std.fmt.allocPrint(arena, "--glob=refs/lh/{d}/", .{proposal});
    const replaced = try commits_mod.log(arena, io, &.{ kept, "--not", head, base }, &.{});

    var list: std.ArrayList(Commit) = .empty;
    var next_replaced = replaced.len;
    var next = in_branch.len;
    while (next > 0) : (next -= 1) {
        const commit = in_branch[next - 1];
        while (next_replaced > 0 and replaced[next_replaced - 1].time <= commit.time) : (next_replaced -= 1) {
            try list.append(arena, .{ .info = replaced[next_replaced - 1], .is_replaced = true });
        }
        try list.append(arena, .{ .info = commit, .is_replaced = false });
    }
    while (next_replaced > 0) : (next_replaced -= 1) {
        try list.append(arena, .{ .info = replaced[next_replaced - 1], .is_replaced = true });
    }
    return list.items;
}

// ---- Lines ----

/// Where a line of `from` is in `to`. Null if it was changed or is gone.
pub const Place = struct { path: []const u8, line: ?u32 };

pub fn followLine(arena: Allocator, io: Io, from: []const u8, to: []const u8, place: Place) !?Place {
    if (std.mem.eql(u8, from, to)) return place;
    const patch = git.runOrFail(arena, io, &.{ "diff", "--no-ext-diff", "--no-color", "-M", "-U0", from, to }) catch return null;
    return placeAfter(try diff_mod.parse(arena, patch), place);
}

/// Where a line is after the changes in `files`.
pub fn placeAfter(files: []const diff_mod.File, place: Place) ?Place {
    const file = for (files) |file| {
        if (std.mem.eql(u8, file.old_path orelse file.path, place.path) and file.status != .added) break file;
    } else return place;
    if (file.status == .deleted) return null;
    const line = place.line orelse return .{ .path = file.path, .line = null };
    return .{ .path = file.path, .line = lineAfter(file, line) orelse return null };
}

/// Where a line of the old file is in the new one. Null if it was changed.
pub fn lineAfter(file: diff_mod.File, line: u32) ?u32 {
    var added: u32 = 0;
    var removed: u32 = 0;
    for (file.hunks) |hunk| {
        // The first old line the hunk touches or, for a pure addition, follows.
        const range = diff_mod.parseHunkHeader(hunk.header) orelse return null;
        if (range.old_count == 0) {
            if (range.old_start >= line) break;
        } else {
            if (range.old_start > line) break;
            if (line < range.old_start + range.old_count) return null;
        }
        added += range.new_count;
        removed += range.old_count;
    }
    return line + added - removed;
}

/// The text of a file in a commit, or null if it is not there.
pub fn readFile(arena: Allocator, io: Io, commit: []const u8, path: []const u8) !?[]const u8 {
    const result = try git.run(arena, io, &.{ "cat-file", "blob", try std.fmt.allocPrint(arena, "{s}:{s}", .{ commit, path }) });
    return if (result.success()) result.stdout else null;
}

pub fn countLines(text: []const u8) u32 {
    const newlines = std.mem.countScalar(u8, text, '\n');
    const has_open_line = text.len > 0 and text[text.len - 1] != '\n';
    return @intCast(newlines + @intFromBool(has_open_line));
}

// ---- Merge ----

pub const MergeResult = union(enum) {
    /// The tree of the merge.
    clean: []const u8,
    /// The files with conflicts.
    conflicts: []const []const u8,
};

/// Merges two commits without touching any working tree.
pub fn tryMerge(arena: Allocator, io: Io, base: []const u8, head: []const u8) !MergeResult {
    return parseMerge(arena, try git.run(arena, io, &mergeArgs(base, head)));
}

pub fn mergeArgs(base: []const u8, head: []const u8) [7][]const u8 {
    return .{ "merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", base, head };
}

/// The result of git with `mergeArgs`.
pub fn parseMerge(arena: Allocator, result: git.GitResult) !MergeResult {
    if (result.exit_code > 1) return error.GitCommandFailed;
    var parts = std.mem.tokenizeScalar(u8, result.stdout, 0);
    const tree = parts.next() orelse return error.GitCommandFailed;
    if (result.success()) return .{ .clean = trim(tree) };
    var files: std.ArrayList([]const u8) = .empty;
    while (parts.next()) |file| try files.append(arena, file);
    return .{ .conflicts = files.items };
}

/// Makes a commit and returns its hash. No branch gets it.
pub fn commitTree(arena: Allocator, io: Io, tree: []const u8, parents: []const []const u8, message: []const u8) ![]const u8 {
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(arena, &.{ "commit-tree", tree, "-m", message });
    for (parents) |parent| try args.appendSlice(arena, &.{ "-p", parent });
    return trim(try git.runOrFail(arena, io, args.items));
}

/// Moves a branch from `old` to `new`, which has `old` before it, with the files
/// where the branch is checked out. Returns why it failed, or null.
pub fn advance(arena: Allocator, io: Io, branch: []const u8, old: []const u8, new: []const u8) !?[]const u8 {
    const result = if (try git.worktreeOf(arena, io, branch)) |worktree|
        try git.runIn(arena, io, worktree, &.{ "merge", "--ff-only", "--quiet", new })
    else
        try git.run(arena, io, &.{ "update-ref", "-m", "lh: merge", try std.fmt.allocPrint(arena, "refs/heads/{s}", .{branch}), new, old });
    return if (result.success()) null else trim(result.stderr);
}

/// The worktree that has the branch and changes in its tracked files, or null.
pub fn dirtyWorktree(arena: Allocator, io: Io, branch: []const u8) !?[]const u8 {
    const worktree = try git.worktreeOf(arena, io, branch) orelse return null;
    return if (try isDirty(arena, io, worktree)) worktree else null;
}

fn isDirty(arena: Allocator, io: Io, worktree: []const u8) !bool {
    const result = git.runIn(arena, io, worktree, &.{ "status", "--porcelain", "--untracked-files=no" }) catch |err| switch (err) {
        // git lists a worktree until `git worktree prune`, also when its folder is gone.
        error.FileNotFound => return false,
        else => return err,
    };
    if (!result.success()) return error.GitCommandFailed;
    return result.stdout.len > 0;
}

/// Deletes a merged branch that is still at `head`, and its worktree if lh made it.
/// `root` is the main worktree. Returns why the branch was kept, or null.
pub fn deleteMerged(arena: Allocator, io: Io, root: []const u8, branch: []const u8, base_branch: []const u8, head: []const u8) !?[]const u8 {
    const current = try tip(arena, io, branch) orelse return null;
    if (!std.mem.eql(u8, current, head)) return "it has newer commits";
    if (try git.worktreeOf(arena, io, branch)) |worktree| {
        const lh_worktrees = try std.fs.path.join(arena, &.{ root, paths.worktrees_dir, "" });
        const result = if (std.mem.eql(u8, worktree, root))
            try git.runIn(arena, io, root, &.{ "switch", "--quiet", base_branch })
        else if (std.mem.startsWith(u8, worktree, lh_worktrees))
            try git.runIn(arena, io, root, &.{ "worktree", "remove", worktree })
        else
            return try std.fmt.allocPrint(arena, "it is checked out in {s}", .{worktree});
        if (!result.success()) return trim(result.stderr);
    }
    // After a squash git does not see the branch as merged, so `git branch -d` would refuse.
    const ref = try std.fmt.allocPrint(arena, "refs/heads/{s}", .{branch});
    const result = try git.runIn(arena, io, root, &.{ "update-ref", "-d", ref, head });
    return if (result.success()) null else trim(result.stderr);
}

const testing = std.testing;

test placeAfter {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const files = try diff_mod.parse(arena.allocator(),
        \\diff --git a/old.ts b/new.ts
        \\rename from old.ts
        \\rename to new.ts
        \\--- a/old.ts
        \\+++ b/new.ts
        \\@@ -2,0 +3,2 @@
        \\+one
        \\+two
        \\@@ -5,2 +8 @@
        \\-five
        \\-six
        \\+FIVE
        \\diff --git a/gone.ts b/gone.ts
        \\deleted file mode 100644
        \\--- a/gone.ts
        \\+++ /dev/null
        \\@@ -1 +0,0 @@
        \\-x
        \\
    );
    const expected = [_]struct { u32, ?u32 }{ .{ 2, 2 }, .{ 3, 5 }, .{ 5, null }, .{ 6, null }, .{ 7, 8 } };
    for (expected) |pair| {
        const after = placeAfter(files, .{ .path = "old.ts", .line = pair[0] });
        try testing.expectEqual(pair[1], if (after) |place| place.line else null);
    }
    try testing.expectEqualStrings("new.ts", placeAfter(files, .{ .path = "old.ts", .line = null }).?.path);
    try testing.expectEqual(null, placeAfter(files, .{ .path = "gone.ts", .line = 1 }));
    try testing.expectEqual(4, placeAfter(files, .{ .path = "other.ts", .line = 4 }).?.line);
}

test countLines {
    try testing.expectEqual(0, countLines(""));
    try testing.expectEqual(2, countLines("a\nb\n"));
    try testing.expectEqual(2, countLines("a\nb"));
}
