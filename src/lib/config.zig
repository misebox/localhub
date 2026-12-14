const std = @import("std");
const Io = std.Io;
const files = @import("files.zig");
const paths = @import("paths.zig");

pub const path = paths.localhub_dir ++ "/config";
/// Held while reading, changing and writing the config.
pub const lock_path = paths.localhub_dir ++ "/tmp/config.lock";

pub const Config = struct {
    repository_name: []const u8,
    version: []const u8,
    /// Branch that new issue branches start from. Empty if not set.
    base_branch: []const u8,
    next_issue_id: u32,
    next_review_id: u32,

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
        .next_issue_id = 1,
        .next_review_id = 1,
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
            } else if (std.mem.eql(u8, key, "next_issue_id")) {
                config.next_issue_id = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfig;
            } else if (std.mem.eql(u8, key, "next_review_id")) {
                config.next_review_id = std.fmt.parseInt(u32, value, 10) catch return error.InvalidConfig;
            }
        }
    }

    return config;
}

pub fn replace(allocator: std.mem.Allocator, field: *[]const u8, value: []const u8) !void {
    const copy = try allocator.dupe(u8, value);
    allocator.free(field.*);
    field.* = copy;
}

/// Write config to file.
pub fn write(io: Io, config_path: []const u8, config: Config) !void {
    var buf: [2048]u8 = undefined;
    const content = try std.fmt.bufPrint(&buf,
        \\repository_name = {s}
        \\version = {s}
        \\base_branch = {s}
        \\next_issue_id = {d}
        \\next_review_id = {d}
        \\
    , .{ config.repository_name, config.version, config.base_branch, config.next_issue_id, config.next_review_id });
    try files.writeAtomic(io, config_path, content);
}
