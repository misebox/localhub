//! What the answers of the API are made from.

const std = @import("std");
const App = @import("../lib/app.zig").App;
const branches = @import("../lib/branches.zig");
const git_mod = @import("../lib/git.zig");
const GitCache = @import("../lib/git_cache.zig").GitCache;

/// Shorter ones are too easily the hash of another commit.
const min_hash = 7;

pub const Context = struct {
    app: *App,
    cache: *GitCache,

    /// Runs git with arguments that name commits only by their whole hash.
    pub fn git(context: Context, args: []const []const u8) !git_mod.GitResult {
        return context.cache.run(context.app.arena, context.app.io, args);
    }

    /// The commit of a branch, or of a whole or short hash.
    pub fn getCommit(context: Context, ref: []const u8) ![]const u8 {
        const app = context.app;
        if (try branches.tip(app.arena, app.io, ref)) |commit| return commit;
        if (isHash(ref)) {
            const name = try std.fmt.allocPrint(app.arena, "{s}^{{commit}}", .{ref});
            const result = try git_mod.run(app.arena, app.io, &.{ "rev-parse", "--verify", "--quiet", name });
            if (result.success()) return std.mem.trim(u8, result.stdout, " \r\n");
        }
        return app.db.refuse(error.NotFound, "there is no branch or commit {s}", .{ref});
    }

    /// The text of a file, or null if the commit does not have it.
    pub fn readFile(context: Context, commit: []const u8, path: []const u8) !?[]const u8 {
        const name = try std.fmt.allocPrint(context.app.arena, "{s}:{s}", .{ commit, path });
        const result = try context.git(&.{ "cat-file", "blob", name });
        return if (result.success()) result.stdout else null;
    }
};

fn isHash(ref: []const u8) bool {
    if (ref.len < min_hash) return false;
    for (ref) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}
