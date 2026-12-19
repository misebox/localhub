//! `lh claude install` and `lh claude uninstall`: the skills and hooks of lh
//! for Claude Code, in the project's .claude/ or, with --global, the user's.

const std = @import("std");
const Io = std.Io;
const claude = @import("../lib/claude.zig");
const cli = @import("../lib/cli.zig");
const files = @import("../lib/files.zig");
const paths = @import("../lib/paths.zig");

const Allocator = std.mem.Allocator;
const Place = claude.Place;

pub const usage =
    \\Usage: lh claude install [--global] [--dry-run]
    \\
    \\Install the skills /lh-work, /lh-review, /lh-issue and /lh-status, and merge
    \\lh's hooks and the permission Bash(lh:*) into the settings. Other settings
    \\are kept; settings that cannot be read are left as they are, and lh's are
    \\written next to them as .lh-new. Running it again installs the new version
    \\of each file you have not edited; for one you edited, the new version is
    \\written next to it as .lh-new. Hooks with the older command names, such as
    \\`lh session-start`, are replaced with `lh hook <name>`.
    \\
    \\  (default)  in this project: .claude/skills/<name>/SKILL.md and
    \\             .claude/settings.local.json
    \\  --global   for all projects: ~/.claude/skills/<name>/SKILL.md and
    \\             ~/.claude/settings.json ($CLAUDE_CONFIG_DIR instead of ~/.claude).
    \\             The skills load only when you call them
    \\  --dry-run  list what would change without writing
    \\
    \\The hooks do nothing outside a localhub project. Undo with `lh claude uninstall`.
    \\
;

pub const uninstall_usage =
    \\Usage: lh claude uninstall [--global] [--dry-run]
    \\
    \\Remove what `lh claude install` added, from the same place: the skills you
    \\have not edited, and lh's hooks and Bash(lh:*) from the settings. A settings
    \\file left empty is deleted.
    \\
    \\  --global   from ~/.claude/ ($CLAUDE_CONFIG_DIR) instead of this project
    \\  --dry-run  list what would change without changing anything
    \\
;

const Options = struct { global: bool = false, dry_run: bool = false };

const Action = enum { create, update, unchanged, keep, merge, remove, edit };

pub fn install(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, args: []const [:0]const u8, in_project: bool) !void {
    const options = parse(io, args, "install");
    const place = try placeFor(arena, io, environ, options, in_project);
    if (options.dry_run) try cli.write(io, "Dry run: nothing is written.\n");

    var record = try files.readOptional(io, arena, place.record, 1 << 20) orelse "";
    inline for (claude.skills) |skill| {
        const path = try place.skillPath(arena, skill.name);
        const content = if (place.global) comptime claude.skillContent(skill, true) else comptime claude.skillContent(skill, false);
        const action = try planSkill(arena, io, path, content, record);
        try report(io, action, path, if (action == .keep) "edited; new version saved as " ++ claude.new_suffix else "");
        if (!options.dry_run) try writeSkill(arena, io, path, content, action);
        if (action != .keep) record = try claude.withRecord(arena, record, path, &claude.hashHex(content));
    }
    if (!options.dry_run) try claude.saveRecord(io, place.record, record);

    try installSettings(arena, io, place.settings, options.dry_run);

    if (place.global) return;
    try cli.write(io,
        \\
        \\To keep these files out of git, run if needed (lh does not):
        \\  echo 'settings.local.json' >> .claude/.gitignore
        \\  echo 'skills/lh-*' >> .claude/.gitignore
        \\Or, to keep all of .claude/ out of git:
        \\  echo '*' >> .claude/.gitignore
        \\
    );
}

pub fn uninstall(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, args: []const [:0]const u8, in_project: bool) !void {
    const options = parse(io, args, "uninstall");
    const place = try placeFor(arena, io, environ, options, in_project);
    if (options.dry_run) try cli.write(io, "Dry run: nothing is changed.\n");

    var record = try files.readOptional(io, arena, place.record, 1 << 20) orelse "";
    inline for (claude.skills) |skill| {
        const path = try place.skillPath(arena, skill.name);
        const content = if (place.global) comptime claude.skillContent(skill, true) else comptime claude.skillContent(skill, false);
        try removeNew(arena, io, path, options.dry_run);
        if (try files.readOptional(io, arena, path, 1 << 20)) |existing| {
            if (isLhs(existing, content, claude.recordedHash(record, path))) {
                try report(io, .remove, path, "");
                if (!options.dry_run) {
                    try Io.Dir.cwd().deleteFile(io, path);
                    deleteEmptyDir(io, std.fs.path.dirname(path) orelse ".");
                }
                record = try claude.withRecord(arena, record, path, null);
            } else {
                try report(io, .keep, path, "edited since lh wrote it; not removed");
            }
        }
    }
    if (!options.dry_run) try claude.saveRecord(io, place.record, record);

    try uninstallSettings(arena, io, place.settings, options.dry_run);
    if (options.dry_run) return;
    deleteEmptyDir(io, try std.fs.path.join(arena, &.{ place.dir, "skills" }));
    if (!place.global) deleteEmptyDir(io, place.dir);
}

fn parse(io: Io, args: []const [:0]const u8, comptime verb: []const u8) Options {
    var options: Options = .{};
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--global")) {
            options.global = true;
        } else if (std.mem.eql(u8, arg, "--dry-run")) {
            options.dry_run = true;
        } else {
            cli.fail(io, "unknown argument: {s} (usage: lh claude " ++ verb ++ " [--global] [--dry-run])", .{arg});
        }
    }
    return options;
}

fn placeFor(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, options: Options, in_project: bool) !Place {
    if (!options.global) {
        if (!in_project) cli.fail(io, "not a localhub project (run `lh init` first, or use --global)", .{});
        return Place.project;
    }
    return Place.user(arena, environ) catch |err| switch (err) {
        error.NoHome => cli.fail(io, "HOME is not set: set it or CLAUDE_CONFIG_DIR", .{}),
        else => return err,
    };
}

fn report(io: Io, action: Action, path: []const u8, note: []const u8) !void {
    try cli.report(io, @tagName(action), path, note);
}

/// Whether a file is as lh wrote it: the current version, or what the record says.
fn isLhs(existing: []const u8, content: []const u8, recorded: ?[]const u8) bool {
    if (std.mem.eql(u8, existing, content)) return true;
    const hash = recorded orelse return false;
    return std.mem.eql(u8, &claude.hashHex(existing), hash);
}

// ---- Skills ----

fn planSkill(arena: Allocator, io: Io, path: []const u8, content: []const u8, record: []const u8) !Action {
    const existing = try files.readOptional(io, arena, path, 1 << 20) orelse return .create;
    if (std.mem.eql(u8, existing, content)) return .unchanged;
    return if (isLhs(existing, content, claude.recordedHash(record, path))) .update else .keep;
}

fn writeSkill(arena: Allocator, io: Io, path: []const u8, content: []const u8, action: Action) !void {
    const new_path = try std.mem.concat(arena, u8, &.{ path, claude.new_suffix });
    switch (action) {
        .create, .update => {
            if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
            try files.writeAtomic(io, path, content);
            // Left from when the file was one the user edited.
            if (files.exists(io, new_path)) try Io.Dir.cwd().deleteFile(io, new_path);
        },
        .keep => try files.writeAtomic(io, new_path, content),
        else => {},
    }
}

fn removeNew(arena: Allocator, io: Io, path: []const u8, dry_run: bool) !void {
    const new_path = try std.mem.concat(arena, u8, &.{ path, claude.new_suffix });
    if (!files.exists(io, new_path)) return;
    try report(io, .remove, new_path, "");
    if (!dry_run) try Io.Dir.cwd().deleteFile(io, new_path);
}

fn deleteEmptyDir(io: Io, path: []const u8) void {
    Io.Dir.cwd().deleteDir(io, path) catch {};
}

// ---- Settings ----

fn installSettings(arena: Allocator, io: Io, path: []const u8, dry_run: bool) !void {
    const new_path = try std.mem.concat(arena, u8, &.{ path, claude.new_suffix });
    const existing = try files.readOptional(io, arena, path, 1 << 20) orelse {
        try report(io, .create, path, "lh hooks and " ++ claude.permission);
        if (dry_run) return;
        if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
        return files.writeAtomic(io, path, claude.hooks_template);
    };
    var root = parseObject(arena, existing) orelse {
        try report(io, .keep, path, "could not parse; lh hooks saved as " ++ claude.new_suffix);
        if (!dry_run) try files.writeAtomic(io, new_path, claude.hooks_template);
        return;
    };
    if (!try claude.mergeSettings(arena, &root)) return report(io, .unchanged, path, "");
    try report(io, .merge, path, "lh hooks and " ++ claude.permission ++ " merged; other settings kept");
    if (dry_run) return;
    try files.writeAtomic(io, path, try claude.formatSettings(arena, root));
    if (files.exists(io, new_path)) try Io.Dir.cwd().deleteFile(io, new_path);
}

fn uninstallSettings(arena: Allocator, io: Io, path: []const u8, dry_run: bool) !void {
    try removeNew(arena, io, path, dry_run);
    const existing = try files.readOptional(io, arena, path, 1 << 20) orelse return;
    var root = parseObject(arena, existing) orelse return report(io, .keep, path, "could not parse; remove lh hooks by hand");

    var commands: std.ArrayList([]const u8) = .empty;
    try commands.appendSlice(arena, try claude.templateCommands(arena));
    try commands.appendSlice(arena, &claude.legacy_hook_commands);
    if (!try claude.removeSettings(arena, &root, commands.items, true)) return report(io, .unchanged, path, "");

    if (root.object.count() == 0) {
        try report(io, .remove, path, "only lh settings were in it");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, path);
        return;
    }
    try report(io, .edit, path, "lh hooks and " ++ claude.permission ++ " removed; other settings kept");
    if (!dry_run) try files.writeAtomic(io, path, try claude.formatSettings(arena, root));
}

/// The settings as a JSON object, or null if they cannot be read as one.
fn parseObject(arena: Allocator, text: []const u8) ?std.json.Value {
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{}) catch return null;
    return if (value == .object) value else null;
}
