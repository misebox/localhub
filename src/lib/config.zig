const std = @import("std");
const Io = std.Io;
const files = @import("files.zig");
const git = @import("git.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");

pub const path = paths.localhub_dir ++ "/config";
/// Held while reading, changing and writing the config.
pub const lock_path = paths.localhub_dir ++ "/tmp/config.lock";

pub const Config = struct {
    repository_name: []const u8,
    version: []const u8,
    /// Branch that new issue branches start from. Empty if not set.
    base_branch: []const u8,
    /// Whether unresolved comments stop an approval and a merge.
    require_resolved: bool = false,
    delete_branch_on_merge: bool = true,
    /// Only in projects that still keep issues in files.
    next_issue_id: ?u32 = null,
    next_review_id: ?u32 = null,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        allocator.free(self.repository_name);
        allocator.free(self.version);
        allocator.free(self.base_branch);
    }
};

/// Read config from .localhub/config file.
pub fn read(allocator: std.mem.Allocator, io: Io, config_path: []const u8) !Config {
    const content = try Io.Dir.cwd().readFileAlloc(io, config_path, allocator, .limited(4096));
    defer allocator.free(content);

    var config = Config{
        .repository_name = try allocator.dupe(u8, ""),
        .version = try allocator.dupe(u8, ""),
        .base_branch = try allocator.dupe(u8, ""),
    };
    errdefer config.deinit(allocator);

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;

        if (std.mem.findScalar(u8, trimmed, '=')) |eq_pos| {
            const key = std.mem.trim(u8, trimmed[0..eq_pos], " \t");
            const value = std.mem.trim(u8, trimmed[eq_pos + 1 ..], " \t");

            if (std.mem.eql(u8, key, "repository_name")) {
                try replace(allocator, &config.repository_name, value);
            } else if (std.mem.eql(u8, key, "version")) {
                try replace(allocator, &config.version, value);
            } else if (std.mem.eql(u8, key, "base_branch")) {
                try replace(allocator, &config.base_branch, value);
            } else if (std.mem.eql(u8, key, "require_resolved")) {
                config.require_resolved = parseBool(value) orelse return error.InvalidConfig;
            } else if (std.mem.eql(u8, key, "delete_branch_on_merge")) {
                config.delete_branch_on_merge = parseBool(value) orelse return error.InvalidConfig;
            } else if (std.mem.eql(u8, key, "next_issue_id")) {
                config.next_issue_id = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfig;
            } else if (std.mem.eql(u8, key, "next_review_id")) {
                config.next_review_id = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfig;
            }
        }
    }

    return config;
}

pub fn parseBool(text: []const u8) ?bool {
    if (std.mem.eql(u8, text, "true")) return true;
    if (std.mem.eql(u8, text, "false")) return false;
    return null;
}

pub fn replace(allocator: std.mem.Allocator, field: *[]const u8, value: []const u8) !void {
    const copy = try allocator.dupe(u8, value);
    allocator.free(field.*);
    field.* = copy;
}

/// Settings to change; null keeps one as it is.
pub const Change = struct {
    repository_name: ?[]const u8 = null,
    base_branch: ?[]const u8 = null,
    require_resolved: ?bool = null,
    delete_branch_on_merge: ?bool = null,

    const max_name = 200;

    /// Why it cannot be made, or null if it can.
    pub fn problem(change: Change, arena: std.mem.Allocator, io: Io) !?[]const u8 {
        if (change.repository_name) |name| {
            for (name) |c| if (std.ascii.isControl(c)) return "repository_name must be one line";
            if (name.len > max_name) return std.fmt.comptimePrint("repository_name can have {d} bytes at most", .{max_name});
        }
        if (change.base_branch) |branch| {
            if (branch.len > 0 and (!try git.isValidBranchName(arena, io, branch) or !try git.branchExists(arena, io, branch))) {
                return try std.fmt.allocPrint(arena, "branch {s} does not exist", .{branch});
            }
        }
        return null;
    }

    /// Writes the settings and returns all of them. `problem` has found none.
    pub fn apply(change: Change, arena: std.mem.Allocator, io: Io) !Config {
        var lk = try lock_mod.Lock.acquire(io, lock_path);
        defer lk.release();
        var config = try read(arena, io, path);
        if (change.repository_name) |name| try replace(arena, &config.repository_name, name);
        if (change.base_branch) |branch| try replace(arena, &config.base_branch, branch);
        if (change.require_resolved) |is_on| config.require_resolved = is_on;
        if (change.delete_branch_on_merge) |is_on| config.delete_branch_on_merge = is_on;
        try write(io, path, config);
        return config;
    }
};

/// Write config to file.
pub fn write(io: Io, config_path: []const u8, config: Config) !void {
    var buf: [2048]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try w.print(
        \\repository_name = {s}
        \\version = {s}
        \\base_branch = {s}
        \\require_resolved = {}
        \\delete_branch_on_merge = {}
        \\
    , .{ config.repository_name, config.version, config.base_branch, config.require_resolved, config.delete_branch_on_merge });
    if (config.next_issue_id) |id| try w.print("next_issue_id = {d}\n", .{id});
    if (config.next_review_id) |id| try w.print("next_review_id = {d}\n", .{id});
    try files.writeAtomic(io, config_path, w.buffered());
}
