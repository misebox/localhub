const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cli = @import("../lib/cli.zig");
const Exclude = @import("../lib/exclude.zig").Exclude;
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const global_config = @import("../lib/global_config.zig");
const paths = @import("../lib/paths.zig");
const update = @import("update.zig");

const lh = paths.localhub_dir;

const Action = enum {
    remove,
    /// Left as is: the user edited it, or it could not be read.
    keep,
    /// lh's part is taken out; the rest of the file stays.
    edit,
    unchanged,
    purge,
};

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

    // Slash commands and hook scripts
    const installed = try files.readOptional(io, arena, update.installed_record_path, 1 << 20) orelse "";
    var kept_command = false;
    for (update.managed_files) |m| {
        // With --purge, files in .localhub/ go with the directory.
        if (purge and std.mem.startsWith(u8, m.path, lh ++ "/")) continue;

        const new_path = try std.mem.concat(arena, u8, &.{ m.path, update.new_suffix });
        if (files.exists(io, new_path)) {
            try report(io, .remove, new_path, "");
            if (!dry_run) try Io.Dir.cwd().deleteFile(io, new_path);
        }

        const existing = try files.readOptional(io, arena, m.path, 1 << 20) orelse continue;
        if (update.writtenByLh(m, existing, installed)) {
            try report(io, .remove, m.path, "");
            if (!dry_run) try Io.Dir.cwd().deleteFile(io, m.path);
        } else {
            try report(io, .keep, m.path, "edited since lh wrote it; not removed");
            if (std.mem.startsWith(u8, m.path, update.commands_dir)) kept_command = true;
        }
    }

    // settings.local.json
    const settings_gone = try uninstallSettings(arena, io, dry_run);
    if (!dry_run) {
        deleteEmptyDir(io, update.commands_dir);
        deleteEmptyDir(io, ".claude");
    }

    // CLAUDE.local.md
    const claude_md_gone = try uninstallPrompts(arena, io, dry_run, installed);

    try unregister(arena, io, environ, dry_run);

    // .localhub/
    if (purge) {
        try report(io, .purge, lh ++ "/", "issues, proposals, memory and all other lh data");
        if (!dry_run) try Io.Dir.cwd().deleteTree(io, lh);
        try removeLegacyRemote(arena, io, dry_run);
    }

    // .git/info/exclude: drop an entry only once nothing it covers is left.
    var removable: std.ArrayList([]const u8) = .empty;
    for (update.excluded_patterns) |pattern| {
        const still_needed =
            (std.mem.eql(u8, pattern, "/" ++ lh ++ "/") and !purge) or
            (std.mem.eql(u8, pattern, "/" ++ update.claude_md_path) and !claude_md_gone) or
            (std.mem.eql(u8, pattern, "/" ++ update.settings_path) and !settings_gone) or
            (std.mem.eql(u8, pattern, "/" ++ update.commands_dir ++ "/lh-*.md") and kept_command);
        if (!still_needed) try removable.append(arena, pattern);
    }
    const exclude = try Exclude.read(arena, io);
    const new_exclude = try exclude.without(arena, removable.items);
    if (std.mem.eql(u8, new_exclude, exclude.content)) {
        try report(io, .unchanged, exclude.path, "");
    } else {
        try report(io, .edit, exclude.path, "lh entries for removed files");
        if (!dry_run) try files.writeAtomic(io, exclude.path, new_exclude);
    }

    try update.reportLegacy(arena, io);

    if (!purge) {
        try cli.write(io,
            \\
            \\Kept .localhub/ (issues, proposals, memory). It stays out of commits.
            \\To delete it as well, run `lh uninstall --purge`.
            \\
        );
    }
}

/// Takes the project out of the global config.
fn unregister(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, dry_run: bool) !void {
    const dirs = try global_config.Dirs.fromEnviron(arena, environ);
    const root = try global_config.currentRoot(arena, io);
    const config = try update.readGlobal(arena, io, dirs);
    const i = config.findByPath(root) orelse return;
    const note = try std.fmt.allocPrint(arena, "project {s}", .{config.projects[i].name});
    try report(io, .edit, try dirs.configPath(arena), note);
    if (dry_run) return;
    global_config.update(arena, io, dirs, global_config.Removal{ .root = root }) catch |err| switch (err) {
        error.ConfigLocked => cli.fail(io, "another lh is changing the global config: try again", .{}),
        else => return err,
    };
}

fn report(io: Io, action: Action, path: []const u8, note: []const u8) !void {
    if (note.len == 0) {
        try cli.print(io, "  {s: <10} {s}\n", .{ @tagName(action), path });
    } else {
        try cli.print(io, "  {s: <10} {s} ({s})\n", .{ @tagName(action), path, note });
    }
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

fn deleteEmptyDir(io: Io, path: []const u8) void {
    Io.Dir.cwd().deleteDir(io, path) catch {};
}

// ── settings.local.json ────────────────────────────────────────────

/// Take lh's hooks and permission out of settings.local.json. Returns whether the file is gone.
fn uninstallSettings(arena: Allocator, io: Io, dry_run: bool) !bool {
    const path = update.settings_path;
    const new_path = path ++ update.new_suffix;
    if (files.exists(io, new_path)) {
        try report(io, .remove, new_path, "");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, new_path);
    }

    const existing = try files.readOptional(io, arena, path, 1 << 20) orelse return true;
    var value = std.json.parseFromSliceLeaky(std.json.Value, arena, existing, .{}) catch {
        try report(io, .keep, path, "could not parse; remove lh hooks by hand");
        return false;
    };
    if (value != .object) {
        try report(io, .keep, path, "not a JSON object; remove lh hooks by hand");
        return false;
    }

    const template = try std.json.parseFromSliceLeaky(std.json.Value, arena, update.hooks_template, .{});
    var lh_commands: std.ArrayList([]const u8) = .empty;
    try collectCommands(arena, template, &lh_commands);
    try lh_commands.appendSlice(arena, &update.legacy_hook_commands);

    if (!try removeLhSettings(arena, &value, lh_commands.items)) {
        try report(io, .unchanged, path, "");
        return false;
    }

    if (value.object.count() == 0) {
        try report(io, .remove, path, "only lh settings were in it");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, path);
        return true;
    }
    try report(io, .edit, path, "lh hooks and Bash(lh:*) removed; other settings kept");
    if (!dry_run) {
        const output = try std.json.Stringify.valueAlloc(arena, value, .{ .whitespace = .indent_2 });
        try files.writeAtomic(io, path, try std.mem.concat(arena, u8, &.{ output, "\n" }));
    }
    return false;
}

/// Every "command" string in the hook template.
fn collectCommands(arena: Allocator, value: std.json.Value, out: *std.ArrayList([]const u8)) !void {
    switch (value) {
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |entry| {
                if (std.mem.eql(u8, entry.key_ptr.*, "command") and entry.value_ptr.* == .string) {
                    try out.append(arena, entry.value_ptr.string);
                } else {
                    try collectCommands(arena, entry.value_ptr.*, out);
                }
            }
        },
        .array => |arr| for (arr.items) |item| try collectCommands(arena, item, out),
        else => {},
    }
}

/// Remove hooks running `lh_commands`, and the Bash(lh:*) permission, dropping
/// containers left empty by the removal. Returns whether anything changed.
fn removeLhSettings(arena: Allocator, root: *std.json.Value, lh_commands: []const []const u8) !bool {
    var changed = false;

    if (root.object.getPtr("hooks")) |hooks| if (hooks.* == .object) {
        var emptied: std.ArrayList([]const u8) = .empty;
        var it = hooks.object.iterator();
        while (it.next()) |event| {
            if (event.value_ptr.* != .array) continue;
            if (removeHooks(&event.value_ptr.array, lh_commands)) {
                changed = true;
                if (event.value_ptr.array.items.len == 0) try emptied.append(arena, event.key_ptr.*);
            }
        }
        for (emptied.items) |key| _ = hooks.object.orderedRemove(key);
        if (emptied.items.len > 0 and hooks.object.count() == 0) _ = root.object.orderedRemove("hooks");
    };

    if (root.object.getPtr("permissions")) |perms| if (perms.* == .object) {
        if (perms.object.getPtr("allow")) |allow| if (allow.* == .array) {
            const items = &allow.array;
            var i: usize = 0;
            var removed = false;
            while (i < items.items.len) {
                const item = items.items[i];
                if (item == .string and std.mem.eql(u8, item.string, "Bash(lh:*)")) {
                    _ = items.orderedRemove(i);
                    removed = true;
                } else {
                    i += 1;
                }
            }
            if (removed) {
                changed = true;
                if (items.items.len == 0) _ = perms.object.orderedRemove("allow");
                if (perms.object.count() == 0) _ = root.object.orderedRemove("permissions");
            }
        };
    };

    return changed;
}

/// Remove hooks running `lh_commands` from matcher groups; drop groups left empty.
fn removeHooks(groups: *std.json.Array, lh_commands: []const []const u8) bool {
    var changed = false;
    var i: usize = 0;
    while (i < groups.items.len) {
        const inner = if (groups.items[i] == .object) groups.items[i].object.getPtr("hooks") else null;
        if (inner) |hooks| if (hooks.* == .array) {
            var removed = false;
            var j: usize = 0;
            while (j < hooks.array.items.len) {
                if (isLhHook(hooks.array.items[j], lh_commands)) {
                    _ = hooks.array.orderedRemove(j);
                    removed = true;
                } else {
                    j += 1;
                }
            }
            if (removed) changed = true;
            if (removed and hooks.array.items.len == 0) {
                _ = groups.orderedRemove(i);
                continue;
            }
        };
        i += 1;
    }
    return changed;
}

fn isLhHook(hook: std.json.Value, lh_commands: []const []const u8) bool {
    if (hook != .object) return false;
    const cmd = hook.object.get("command") orelse return false;
    if (cmd != .string) return false;
    for (lh_commands) |c| {
        if (std.mem.eql(u8, cmd.string, c)) return true;
    }
    return false;
}

// ── CLAUDE.local.md ────────────────────────────────────────────────

/// Take the localhub section out of CLAUDE.local.md. Returns whether the file is gone.
fn uninstallPrompts(arena: Allocator, io: Io, dry_run: bool, installed: []const u8) !bool {
    const path = update.claude_md_path;
    const new_path = path ++ update.new_suffix;
    if (files.exists(io, new_path)) {
        try report(io, .remove, new_path, "");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, new_path);
    }

    const content = try files.readOptional(io, arena, path, 1 << 20) orelse return true;
    const section = update.findSection(content) orelse {
        try report(io, .unchanged, path, "");
        return false;
    };

    const written_by_lh = update.sectionWrittenByLh(content[section.start..section.end], installed);
    if (!written_by_lh) {
        try report(io, .keep, path, update.prompts_marker ++ " section was edited; remove it by hand");
        return false;
    }

    const ws = " \t\r\n";
    const before = std.mem.trimEnd(u8, content[0..section.start], ws);
    const after = content[section.end..];
    if (before.len == 0 and std.mem.trim(u8, after, ws).len == 0) {
        try report(io, .remove, path, "only the " ++ update.prompts_marker ++ " section was in it");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, path);
        return true;
    }

    const rest = if (before.len == 0)
        after
    else if (after.len == 0)
        try std.mem.concat(arena, u8, &.{ before, "\n" })
    else
        try std.mem.concat(arena, u8, &.{ before, "\n\n", after });
    try report(io, .edit, path, update.prompts_marker ++ " section removed");
    if (!dry_run) try files.writeAtomic(io, path, rest);
    return false;
}

// ── Older versions ─────────────────────────────────────────────────

/// Older versions of `lh init` added a remote "local" pointing into .localhub/.
fn removeLegacyRemote(arena: Allocator, io: Io, dry_run: bool) !void {
    var result = try git.run(arena, io, &.{ "remote", "get-url", "local" });
    if (!result.success()) return;
    if (!std.mem.eql(u8, std.mem.trim(u8, result.stdout, " \r\n"), lh ++ "/local.git")) return;
    try report(io, .remove, "git remote local", "pointed to " ++ lh ++ "/local.git");
    if (!dry_run) result = try git.run(arena, io, &.{ "remote", "remove", "local" });
}

test removeLhSettings {
    const a = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const input =
        \\{"permissions":{"allow":["Bash(lh:*)","Bash(ls:*)"]},
        \\ "hooks":{"Stop":[{"hooks":[{"type":"command","command":"lh flush"}]}],
        \\          "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"},{"type":"command","command":"lh track"}]}]},
        \\ "model":"x"}
    ;
    var value = try std.json.parseFromSliceLeaky(std.json.Value, arena, input, .{});
    try std.testing.expect(try removeLhSettings(arena, &value, &.{ "lh flush", "lh track" }));
    const out = try std.json.Stringify.valueAlloc(arena, value, .{});
    try std.testing.expectEqualStrings(
        \\{"permissions":{"allow":["Bash(ls:*)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"}]}]},"model":"x"}
    , out);
    try std.testing.expect(!try removeLhSettings(arena, &value, &.{ "lh flush", "lh track" }));
}
