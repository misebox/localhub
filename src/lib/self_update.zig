//! What the "Update localhub" button of the dashboard does: `lh update` in each
//! registered project whose files an older lh wrote, with the lh that is
//! installed, then `lh serve` again with it. docs/design.md, "複数のプロジェクト".

const std = @import("std");
const Io = std.Io;
const config_mod = @import("config.zig");
const global_config = @import("global_config.zig");

const Allocator = std.mem.Allocator;

/// The version that the lh at `exe_path` prints, as it is now on disk. Null if
/// it cannot be run.
pub fn installedVersion(arena: Allocator, io: Io, exe_path: []const u8) ?[]const u8 {
    const result = std.process.run(arena, io, .{ .argv = &.{ exe_path, "version" } }) catch return null;
    if (result.term != .exited or result.term.exited != 0) return null;
    const line = std.mem.trim(u8, result.stdout, " \n");
    if (!std.mem.startsWith(u8, line, "lh ")) return null;
    return line["lh ".len..];
}

/// The version of lh that wrote the files of the project at `root`; empty if
/// it has none, null if they cannot be read.
pub fn projectVersion(arena: Allocator, io: Io, root: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ root, config_mod.path }) catch return null;
    const config = config_mod.read(arena, io, path) catch return null;
    return config.version;
}

/// Whether files that `version` wrote need `lh update` by `than`. A version that
/// is not one, such as an empty one, does.
pub fn isOlder(version: []const u8, than: []const u8) bool {
    const newer = std.SemanticVersion.parse(than) catch return false;
    const older = std.SemanticVersion.parse(version) catch return true;
    return older.order(newer) == .lt;
}

/// The projects whose files need `lh update` by the lh of `version`.
pub fn outdated(arena: Allocator, io: Io, projects: []const global_config.Project, version: []const u8) ![]const global_config.Project {
    var list: std.ArrayList(global_config.Project) = .empty;
    for (projects) |project| {
        const written = projectVersion(arena, io, project.path) orelse continue;
        if (isOlder(written, version)) try list.append(arena, project);
    }
    return list.items;
}

pub const Failure = struct { name: []const u8, output: []const u8 };

/// Runs `lh update` with the lh at `exe_path` in each project. Gives those where
/// it failed, with what it printed.
pub fn updateAll(arena: Allocator, io: Io, exe_path: []const u8, projects: []const global_config.Project) ![]const Failure {
    var failures: std.ArrayList(Failure) = .empty;
    for (projects) |project| {
        const result = std.process.run(arena, io, .{
            .argv = &.{ exe_path, "update" },
            .cwd = .{ .path = project.path },
        }) catch |err| {
            try failures.append(arena, .{ .name = project.name, .output = @errorName(err) });
            continue;
        };
        if (result.term == .exited and result.term.exited == 0) continue;
        const output = try std.mem.concat(arena, u8, &.{ result.stdout, result.stderr });
        try failures.append(arena, .{ .name = project.name, .output = output });
    }
    return failures.items;
}

test "isOlder compares versions, and a missing one is older" {
    try std.testing.expect(isOlder("0.6.4", "0.6.5"));
    try std.testing.expect(isOlder("0.9.0", "0.10.0"));
    try std.testing.expect(isOlder("", "0.6.5"));
    try std.testing.expect(!isOlder("0.6.5", "0.6.5"));
    try std.testing.expect(!isOlder("0.7.0", "0.6.5"));
}
