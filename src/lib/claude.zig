//! The files lh installs for Claude Code: skills, and hooks with the Bash(lh:*)
//! permission merged into a settings file. docs/design.md, "Claude Code との連携".

const std = @import("std");
const Io = std.Io;
const files = @import("files.zig");
const global_config = @import("global_config.zig");
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const hooks_template = @embedFile("../resources/hooks.json");
pub const new_suffix = ".lh-new";
pub const permission = "Bash(lh:*)";

pub const Skill = struct { name: []const u8, description: []const u8, body: []const u8 };

pub const skills = [_]Skill{
    .{ .name = "lh-work", .description = "localhub の issue を自律的に処理する。issue を選んで実装し、proposal を作ってマージするまで進める", .body = @embedFile("../resources/skills/lh-work.md") },
    .{ .name = "lh-review", .description = "localhub の proposal を Security、Performance、Style の視点でレビューし、指摘をコメントで残す", .body = @embedFile("../resources/skills/lh-review.md") },
    .{ .name = "lh-issue", .description = "localhub の issue を作る、探す、変える、着手する、閉じる", .body = @embedFile("../resources/skills/lh-issue.md") },
    .{ .name = "lh-status", .description = "localhub のプロジェクトの状況（issue、proposal、パターン）を表示する", .body = @embedFile("../resources/skills/lh-status.md") },
};

/// SKILL.md of a skill. A global one is loaded only when the user calls it, so
/// it stays out of projects without localhub.
pub fn skillContent(comptime skill: Skill, comptime global: bool) []const u8 {
    const invocation = if (global) "disable-model-invocation: true\n" else "";
    return "---\nname: " ++ skill.name ++ "\ndescription: " ++ skill.description ++ "\n" ++ invocation ++ "---\n\n" ++ skill.body;
}

/// Where `lh claude install` writes: the project's .claude/, or with --global
/// the user's ~/.claude/ ($CLAUDE_CONFIG_DIR if that is set).
pub const Place = struct {
    global: bool,
    /// The folder with skills/ in it.
    dir: []const u8,
    settings: []const u8,
    /// Hashes of the files as lh last wrote them, to tell user edits from them.
    record: []const u8,

    pub const project: Place = .{
        .global = false,
        .dir = ".claude",
        .settings = ".claude/settings.local.json",
        .record = paths.localhub_dir ++ "/installed-files",
    };

    pub fn user(arena: Allocator, environ: *const std.process.Environ.Map) !Place {
        const dir = if (environ.get("CLAUDE_CONFIG_DIR")) |d|
            d
        else
            try std.fs.path.join(arena, &.{ environ.get("HOME") orelse return error.NoHome, ".claude" });
        const dirs = try global_config.Dirs.fromEnviron(arena, environ);
        return .{
            .global = true,
            .dir = dir,
            .settings = try std.fs.path.join(arena, &.{ dir, "settings.json" }),
            .record = try std.fs.path.join(arena, &.{ dirs.config, "claude-files" }),
        };
    }

    pub fn skillPath(place: Place, arena: Allocator, name: []const u8) ![]const u8 {
        return std.fs.path.join(arena, &.{ place.dir, "skills", name, "SKILL.md" });
    }

    /// How lh's hooks are in the settings file.
    pub fn hooks(place: Place, arena: Allocator, io: Io) Hooks {
        const read = files.readOptional(io, arena, place.settings, 1 << 20) catch return .none;
        const text = read orelse return .none;
        if (std.mem.find(u8, text, "\"lh hook session-start\"") != null) return .current;
        return if (std.mem.find(u8, text, "\"lh session-start\"") != null) .older else .none;
    }

    /// Whether lh's hooks are in the settings file.
    pub fn isInstalled(place: Place, arena: Allocator, io: Io) bool {
        return place.hooks(arena, io) != .none;
    }
};

/// lh's hooks in a settings file: none, with the older command names such as
/// `lh session-start`, or as `lh claude install` writes them now.
pub const Hooks = enum { none, older, current };

/// Whether lh's hooks are in the project's settings or the user's.
pub fn isInstalledAnywhere(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) bool {
    if (Place.project.isInstalled(arena, io)) return true;
    const user = Place.user(arena, environ) catch return false;
    return user.isInstalled(arena, io);
}

// ---- Record ----

pub fn hashHex(content: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(content, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

/// Hash recorded for path in the "<hash> <path>" lines of the record.
pub fn recordedHash(record: []const u8, path: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, record, '\n');
    while (lines.next()) |line| {
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        if (std.mem.eql(u8, line[space + 1 ..], path)) return line[0..space];
    }
    return null;
}

/// The record with the line of `path` set to `hash`, or taken out if null.
pub fn withRecord(arena: Allocator, record: []const u8, path: []const u8, hash: ?[]const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, record, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        if (std.mem.eql(u8, line[space + 1 ..], path)) continue;
        try out.print(arena, "{s}\n", .{line});
    }
    if (hash) |h| try out.print(arena, "{s} {s}\n", .{ h, path });
    return out.items;
}

test withRecord {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const record = "aaa a/b\nbbb c\n";
    try std.testing.expectEqualStrings("bbb c\nccc a/b\n", try withRecord(arena, record, "a/b", "ccc"));
    try std.testing.expectEqualStrings("aaa a/b\n", try withRecord(arena, record, "c", null));
    try std.testing.expectEqualStrings("bbb", recordedHash(record, "c") orelse return error.TestUnexpectedResult);
    try std.testing.expect(recordedHash(record, "d") == null);
}

/// Writes the record, or deletes it when it is empty.
pub fn saveRecord(io: Io, path: []const u8, record: []const u8) !void {
    if (record.len > 0) {
        if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
        return files.writeAtomic(io, path, record);
    }
    Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

// ---- Settings ----

/// Hook commands that lh no longer registers: older versions' scripts and
/// command names. Installing again replaces them with the template's.
pub const legacy_hook_commands = [_][]const u8{
    "lh session-start",
    "lh track",
    "lh ask-watch",
    "lh flush",
    "lh check-deny",
    "lh log-permission",
    "lh review-watch record",
    "lh review-watch check",
    "$CLAUDE_PROJECT_DIR/.claude/hooks/check-deny.sh",
    "$CLAUDE_PROJECT_DIR/.claude/hooks/log-permission.sh",
    "$CLAUDE_PROJECT_DIR/.localhub/hooks/check-deny.sh",
    "$CLAUDE_PROJECT_DIR/.localhub/hooks/log-permission.sh",
};

/// Every hook command in the template.
pub fn templateCommands(arena: Allocator) ![]const []const u8 {
    const template = try std.json.parseFromSliceLeaky(Value, arena, hooks_template, .{});
    var commands: std.ArrayList([]const u8) = .empty;
    try collectCommands(arena, template, &commands);
    return commands.items;
}

fn collectCommands(arena: Allocator, value: Value, out: *std.ArrayList([]const u8)) !void {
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

/// Merge the template's permission and hooks into `root`, an object, and take
/// out older versions' hooks. Returns whether anything changed.
pub fn mergeSettings(arena: Allocator, root: *Value) !bool {
    const template = try std.json.parseFromSliceLeaky(Value, arena, hooks_template, .{});
    var changed = try addPermission(arena, &root.object);

    const hooks = try objectIn(arena, &root.object, "hooks") orelse return changed;
    var it = template.object.get("hooks").?.object.iterator();
    while (it.next()) |entry| {
        const gop = try hooks.getOrPut(arena, entry.key_ptr.*);
        if (!gop.found_existing) gop.value_ptr.* = .{ .array = .init(arena) };
        if (gop.value_ptr.* != .array) continue;
        const groups = &gop.value_ptr.array;
        changed = removeOldFormat(groups) or changed;
        changed = removeHooks(groups, &legacy_hook_commands) or changed;
        for (entry.value_ptr.array.items) |group| {
            if (hasCommandOf(groups, group)) continue;
            try groups.append(group);
            changed = true;
        }
    }
    return changed;
}

fn addPermission(arena: Allocator, root: *std.json.ObjectMap) !bool {
    const perms = try objectIn(arena, root, "permissions") orelse return false;
    const gop = try perms.getOrPut(arena, "allow");
    if (!gop.found_existing) gop.value_ptr.* = .{ .array = .init(arena) };
    if (gop.value_ptr.* != .array) return false;
    for (gop.value_ptr.array.items) |item| {
        if (item == .string and std.mem.eql(u8, item.string, permission)) return false;
    }
    try gop.value_ptr.array.append(.{ .string = permission });
    return true;
}

/// The object at `key`, made if missing; null if it is something else.
fn objectIn(arena: Allocator, parent: *std.json.ObjectMap, key: []const u8) !?*std.json.ObjectMap {
    const gop = try parent.getOrPut(arena, key);
    if (!gop.found_existing) gop.value_ptr.* = .{ .object = .empty };
    return if (gop.value_ptr.* == .object) &gop.value_ptr.object else null;
}

/// Entries with "command" at the top and no "hooks" array, which Claude Code no longer accepts.
fn removeOldFormat(groups: *std.json.Array) bool {
    var removed = false;
    var i: usize = 0;
    while (i < groups.items.len) {
        const item = groups.items[i];
        if (item == .object and item.object.get("hooks") == null and item.object.get("command") != null) {
            _ = groups.orderedRemove(i);
            removed = true;
        } else {
            i += 1;
        }
    }
    return removed;
}

/// Whether a hook of `groups` runs a command of the template group.
fn hasCommandOf(groups: *const std.json.Array, group: Value) bool {
    const inner = group.object.get("hooks") orelse return false;
    for (inner.array.items) |hook| {
        if (commandOf(hook)) |command| {
            if (runsAny(groups, &.{command})) return true;
        }
    }
    return false;
}

fn runsAny(groups: *const std.json.Array, commands: []const []const u8) bool {
    for (groups.items) |group| {
        const inner = if (group == .object) group.object.get("hooks") else null;
        const hooks = inner orelse continue;
        if (hooks != .array) continue;
        for (hooks.array.items) |hook| {
            if (isOneOf(hook, commands)) return true;
        }
    }
    return false;
}

fn commandOf(hook: Value) ?[]const u8 {
    if (hook != .object) return null;
    const command = hook.object.get("command") orelse return null;
    return if (command == .string) command.string else null;
}

fn isOneOf(hook: Value, commands: []const []const u8) bool {
    const command = commandOf(hook) orelse return false;
    for (commands) |c| {
        if (std.mem.eql(u8, command, c)) return true;
    }
    return false;
}

/// Take out hooks that run `commands`, and with `drop_permission` the
/// Bash(lh:*) permission, dropping what is left empty. Returns whether
/// anything changed.
pub fn removeSettings(arena: Allocator, root: *Value, commands: []const []const u8, drop_permission: bool) !bool {
    var changed = false;

    if (root.object.getPtr("hooks")) |hooks| if (hooks.* == .object) {
        var emptied: std.ArrayList([]const u8) = .empty;
        var it = hooks.object.iterator();
        while (it.next()) |event| {
            if (event.value_ptr.* != .array) continue;
            if (removeHooks(&event.value_ptr.array, commands)) {
                changed = true;
                if (event.value_ptr.array.items.len == 0) try emptied.append(arena, event.key_ptr.*);
            }
        }
        for (emptied.items) |key| _ = hooks.object.orderedRemove(key);
        if (emptied.items.len > 0 and hooks.object.count() == 0) _ = root.object.orderedRemove("hooks");
    };

    if (!drop_permission) return changed;
    if (root.object.getPtr("permissions")) |perms| if (perms.* == .object) {
        if (perms.object.getPtr("allow")) |allow| if (allow.* == .array) {
            const items = &allow.array;
            var removed = false;
            var i: usize = 0;
            while (i < items.items.len) {
                const item = items.items[i];
                if (item == .string and std.mem.eql(u8, item.string, permission)) {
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

/// Remove hooks running `commands` from matcher groups; drop groups left empty.
fn removeHooks(groups: *std.json.Array, commands: []const []const u8) bool {
    var changed = false;
    var i: usize = 0;
    while (i < groups.items.len) {
        const inner = if (groups.items[i] == .object) groups.items[i].object.getPtr("hooks") else null;
        if (inner) |hooks| if (hooks.* == .array) {
            var removed = false;
            var j: usize = 0;
            while (j < hooks.array.items.len) {
                if (isOneOf(hooks.array.items[j], commands)) {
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

pub fn formatSettings(arena: Allocator, value: Value) ![]const u8 {
    const output = try std.json.Stringify.valueAlloc(arena, value, .{ .whitespace = .indent_2 });
    return std.mem.concat(arena, u8, &.{ output, "\n" });
}

test removeSettings {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const input =
        \\{"permissions":{"allow":["Bash(lh:*)","Bash(ls:*)"]},
        \\ "hooks":{"Stop":[{"hooks":[{"type":"command","command":"lh flush"}]}],
        \\          "PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"},{"type":"command","command":"lh track"}]}]},
        \\ "model":"x"}
    ;
    var value = try std.json.parseFromSliceLeaky(Value, arena, input, .{});
    try std.testing.expect(try removeSettings(arena, &value, &.{ "lh flush", "lh track" }, true));
    try std.testing.expectEqualStrings(
        \\{"permissions":{"allow":["Bash(ls:*)"]},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"}]}]},"model":"x"}
    , try std.json.Stringify.valueAlloc(arena, value, .{}));
    try std.testing.expect(!try removeSettings(arena, &value, &.{ "lh flush", "lh track" }, true));
}

test mergeSettings {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const input =
        \\{"model":"x","hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"$CLAUDE_PROJECT_DIR/.localhub/hooks/check-deny.sh"}]}],
        \\ "SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"lh session-start"}]}]}}
    ;
    var value = try std.json.parseFromSliceLeaky(Value, arena, input, .{});
    try std.testing.expect(try mergeSettings(arena, &value));
    const out = try std.json.Stringify.valueAlloc(arena, value, .{});
    try std.testing.expect(std.mem.find(u8, out, ".localhub/hooks") == null);
    try std.testing.expect(std.mem.find(u8, out, "\"lh session-start\"") == null);
    try std.testing.expect(std.mem.find(u8, out, "\"lh hook session-start\"") != null);
    try std.testing.expect(std.mem.find(u8, out, "\"lh hook check-deny\"") != null);
    try std.testing.expect(std.mem.find(u8, out, "\"model\":\"x\"") != null);
    try std.testing.expect(!try mergeSettings(arena, &value));

    try std.testing.expect(try removeSettings(arena, &value, try templateCommands(arena), true));
    try std.testing.expectEqualStrings("{\"model\":\"x\"}", try std.json.Stringify.valueAlloc(arena, value, .{}));
}
