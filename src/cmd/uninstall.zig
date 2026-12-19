const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const claude = @import("../lib/claude.zig");
const cli = @import("../lib/cli.zig");
const git = @import("../lib/git.zig");
const global_config = @import("../lib/global_config.zig");
const legacy = @import("legacy.zig");
const paths = @import("../lib/paths.zig");
const update = @import("update.zig");

const lh = paths.localhub_dir;

/// Undo what `lh init` and `lh update` set up. Data in .localhub/ is kept unless --purge.
pub fn run(gpa: Allocator, io: Io, environ: *const std.process.Environ.Map, args: []const [:0]const u8) !void {
    var dry_run = false;
    var purge = false;
    for (args) |a| {
        if (std.mem.eql(u8, a, "--dry-run")) {
            dry_run = true;
        } else if (std.mem.eql(u8, a, "--purge")) {
            purge = true;
        } else {
            cli.fail(io, "unknown argument: {s} (usage: lh uninstall [--dry-run] [--purge])", .{a});
        }
    }

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (purge and try hasWorktrees(io)) {
        cli.fail(io, "{s}/ has worktrees: remove them with `git worktree remove` first", .{paths.worktrees_dir});
    }
    if (dry_run) try cli.write(io, "Dry run: nothing is changed.\n");

    try legacy.cleanUp(gpa, arena, io, .{ .dry_run = dry_run, .move_worktrees = false });
    try unregister(arena, io, environ, dry_run);

    if (purge) {
        try cli.report(io, "purge", lh ++ "/", "issues, proposals, memory and all other lh data");
        if (!dry_run) try Io.Dir.cwd().deleteTree(io, lh);
        try removeLegacyRemote(arena, io, dry_run);
    } else {
        try cli.write(io,
            \\
            \\Kept .localhub/ (issues, proposals, memory). It stays out of commits.
            \\To delete it as well, run `lh uninstall --purge`.
            \\
        );
    }

    if (claude.Place.project.isInstalled(arena, io)) {
        try cli.write(io, "\nlh's skills and hooks are still in .claude/: remove them with `lh claude uninstall`.\n");
    }
}

/// Takes the project out of the global config.
fn unregister(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, dry_run: bool) !void {
    const dirs = try global_config.Dirs.fromEnviron(arena, environ);
    const root = try global_config.currentRoot(arena, io);
    const config = try update.readGlobal(arena, io, dirs);
    const i = config.findByPath(root) orelse return;
    const note = try std.fmt.allocPrint(arena, "project {s}", .{config.projects[i].name});
    try cli.report(io, "edit", try dirs.configPath(arena), note);
    if (dry_run) return;
    global_config.update(arena, io, dirs, global_config.Removal{ .root = root }) catch |err| switch (err) {
        error.ConfigLocked => cli.fail(io, "another lh is changing the global config: try again", .{}),
        else => return err,
    };
}

fn hasWorktrees(io: Io) !bool {
    var dir = Io.Dir.cwd().openDir(io, paths.worktrees_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer dir.close(io);
    var it = dir.iterate();
    return try it.next(io) != null;
}

/// Older versions of `lh init` added a remote "local" pointing into .localhub/.
fn removeLegacyRemote(arena: Allocator, io: Io, dry_run: bool) !void {
    var result = try git.run(arena, io, &.{ "remote", "get-url", "local" });
    if (!result.success()) return;
    if (!std.mem.eql(u8, std.mem.trim(u8, result.stdout, " \r\n"), lh ++ "/local.git")) return;
    try cli.report(io, "remove", "git remote local", "pointed to " ++ lh ++ "/local.git");
    if (!dry_run) result = try git.run(arena, io, &.{ "remote", "remove", "local" });
}
