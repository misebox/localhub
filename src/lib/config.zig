const std = @import("std");
const paths = @import("paths.zig");

pub const Config = struct {
    repository_name: []const u8,
    version: []const u8,
    next_issue_id: u32,
    next_review_id: u32,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        allocator.free(self.repository_name);
        allocator.free(self.version);
    }
};

/// Read config from .localhub/config file.
pub fn read(allocator: std.mem.Allocator, config_path: []const u8) !Config {
    const content = try std.fs.cwd().readFileAlloc(allocator, config_path, 4096);
    defer allocator.free(content);

    var config = Config{
        .repository_name = try allocator.dupe(u8, ""),
        .version = try allocator.dupe(u8, "0.1.0"),
        .next_issue_id = 1,
        .next_review_id = 1,
    };

    var lines = std.mem.splitScalar(u8, content, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;

        if (std.mem.indexOfScalar(u8, trimmed, '=')) |eq_pos| {
            const key = std.mem.trim(u8, trimmed[0..eq_pos], " \t");
            const value = std.mem.trim(u8, trimmed[eq_pos + 1 ..], " \t");

            if (std.mem.eql(u8, key, "repository_name")) {
                allocator.free(config.repository_name);
                config.repository_name = try allocator.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "version")) {
                allocator.free(config.version);
                config.version = try allocator.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "next_issue_id")) {
                config.next_issue_id = std.fmt.parseInt(u32, value, 10) catch 1;
            } else if (std.mem.eql(u8, key, "next_review_id")) {
                config.next_review_id = std.fmt.parseInt(u32, value, 10) catch 1;
            }
        }
    }

    return config;
}

/// Write config to file.
pub fn write(config_path: []const u8, config: Config) !void {
    const file = try std.fs.cwd().createFile(config_path, .{});
    defer file.close();
    var buf: [1024]u8 = undefined;
    var w = file.writer(&buf);
    try w.interface.print(
        \\repository_name = {s}
        \\version = {s}
        \\next_issue_id = {d}
        \\next_review_id = {d}
        \\
    , .{ config.repository_name, config.version, config.next_issue_id, config.next_review_id });
    try w.interface.flush();
}

/// Read config, apply a mutation, write it back.
pub fn update(allocator: std.mem.Allocator, config_path: []const u8, mutate: *const fn (*Config) void) !void {
    var config = try read(allocator, config_path);
    defer config.deinit(allocator);
    mutate(&config);
    try write(config_path, config);
}
