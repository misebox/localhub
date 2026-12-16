//! Results of git commands, kept in memory.

const std = @import("std");
const git = @import("git.zig");

const Allocator = std.mem.Allocator;

const max_kept_bytes = 64 << 20;

pub const GitCache = struct {
    kept: std.heap.ArenaAllocator,
    results: std.StringHashMapUnmanaged(git.GitResult) = .empty,
    byte_count: usize = 0,

    pub fn init(gpa: Allocator) GitCache {
        return .{ .kept = .init(gpa) };
    }

    pub fn deinit(cache: *GitCache) void {
        cache.kept.deinit();
    }

    /// Runs git, or returns what it printed the last time. Only for commands whose
    /// result never changes: every commit in `args` is given by its hash.
    pub fn run(cache: *GitCache, arena: Allocator, io: std.Io, args: []const []const u8) !git.GitResult {
        const key = try std.mem.join(arena, "\x00", args);
        if (cache.results.get(key)) |known| return copy(arena, known);

        const result = try git.run(arena, io, args);
        const size = key.len + result.stdout.len + result.stderr.len;
        if (size > max_kept_bytes / 4) return result;
        if (cache.byte_count + size > max_kept_bytes) cache.clear();
        const allocator = cache.kept.allocator();
        try cache.results.put(allocator, try allocator.dupe(u8, key), try copy(allocator, result));
        cache.byte_count += size;
        return result;
    }

    /// The caller keeps its result also when the cache is cleared.
    fn copy(allocator: Allocator, result: git.GitResult) !git.GitResult {
        return .{
            .stdout = try allocator.dupe(u8, result.stdout),
            .stderr = try allocator.dupe(u8, result.stderr),
            .exit_code = result.exit_code,
        };
    }

    fn clear(cache: *GitCache) void {
        _ = cache.kept.reset(.free_all);
        cache.results = .empty;
        cache.byte_count = 0;
    }
};
