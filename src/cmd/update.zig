const std = @import("std");
const paths = @import("../lib/paths.zig");
const exclude = @import("../lib/exclude.zig");

// Embedded resources
const hooks_template = @embedFile("../resources/hooks.json");
const review_cmd_template = @embedFile("../resources/lh-review.md");
const issue_cmd_template = @embedFile("../resources/lh-issue.md");
const status_cmd_template = @embedFile("../resources/lh-status.md");
const work_cmd_template = @embedFile("../resources/lh-work.md");
const prompts_template = @embedFile("../resources/claude-md-section.md");
const check_deny_script = @embedFile("../resources/check-deny.sh");
const log_permission_script = @embedFile("../resources/log-permission.sh");

const out_file = std.fs.File.stdout;

const settings_path = ".claude/settings.local.json";
const commands_dir = ".claude/commands";
const hook_scripts_dir = paths.localhub_dir ++ "/hooks";
const claude_md_path = "CLAUDE.local.md";

/// Everything update writes stays out of commits.
const excluded_patterns = [_][]const u8{
    "/" ++ paths.localhub_dir ++ "/",
    "/" ++ claude_md_path,
    "/" ++ settings_path,
    "/" ++ commands_dir ++ "/lh-*.md",
};

/// Hook commands registered by older versions, which kept scripts in .claude/hooks/.
const legacy_hook_commands = [_][]const u8{
    "$CLAUDE_PROJECT_DIR/.claude/hooks/check-deny.sh",
    "$CLAUDE_PROJECT_DIR/.claude/hooks/log-permission.sh",
};

/// Files older versions wrote to places that get committed.
const legacy_files = [_][]const u8{
    ".claude/hooks/check-deny.sh",
    ".claude/hooks/log-permission.sh",
    ".claude/hooks/permission.log",
};

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = args;

    // Ensure all dirs exist (safe for new and old projects)
    const dirs = [_][]const u8{
        paths.localhub_dir ++ "/issues/open",
        paths.localhub_dir ++ "/issues/closed",
        paths.localhub_dir ++ "/issues/blocked",
        paths.localhub_dir ++ "/reviews/active",
        paths.localhub_dir ++ "/reviews/done",
        paths.localhub_dir ++ "/memory",
        paths.localhub_dir ++ "/tmp",
        paths.localhub_dir ++ "/cache",
    };
    for (dirs) |dir| {
        std.fs.cwd().makePath(dir) catch {};
    }

    // Install hooks (merge into existing settings)
    const hooks_result = try installHooks(allocator);
    switch (hooks_result) {
        .installed => try out_file().writeAll("  Hooks: installed\n"),
        .merged => try out_file().writeAll("  Hooks: updated\n"),
        .manual => try out_file().writeAll("  Hooks: could not parse settings, wrote .lh-new\n"),
    }

    // Install slash commands (overwrite)
    try installCommands();
    try out_file().writeAll("  Commands: installed (lh-review, lh-issue, lh-status, lh-work)\n");

    // Install hook scripts
    try installHookScripts();
    try out_file().writeAll("  Hook scripts: installed in " ++ hook_scripts_dir ++ "/ (check-deny.sh, log-permission.sh)\n");

    // Install CLAUDE.local.md section (append if missing)
    const prompts_added = try installPrompts(allocator);
    if (prompts_added) {
        try out_file().writeAll("  " ++ claude_md_path ++ ": section added\n");
    } else {
        try out_file().writeAll("  " ++ claude_md_path ++ ": already present\n");
    }

    try exclude.add(allocator, &excluded_patterns);
    try out_file().writeAll("  Git: all of the above added to .git/info/exclude\n");

    try reportLegacy(allocator);
}

/// List leftovers from older versions; the user decides whether to delete them.
fn reportLegacy(allocator: std.mem.Allocator) !void {
    var found: std.ArrayListUnmanaged(u8) = .empty;
    defer found.deinit(allocator);

    for (legacy_files) |path| {
        std.fs.cwd().access(path, .{}) catch continue;
        try found.appendSlice(allocator, "    ");
        try found.appendSlice(allocator, path);
        try found.append(allocator, '\n');
    }

    if (std.fs.cwd().readFileAlloc(allocator, "CLAUDE.md", 1 << 20)) |content| {
        defer allocator.free(content);
        if (std.mem.indexOf(u8, content, prompts_marker) != null) {
            try found.appendSlice(allocator, "    CLAUDE.md (" ++ prompts_marker ++ " section)\n");
        }
    } else |_| {}

    if (std.fs.cwd().readFileAlloc(allocator, ".gitignore", 1 << 20)) |content| {
        defer allocator.free(content);
        if (std.mem.indexOf(u8, content, paths.localhub_dir ++ "/") != null) {
            try found.appendSlice(allocator, "    .gitignore (" ++ paths.localhub_dir ++ "/ entry)\n");
        }
    } else |_| {}

    if (found.items.len == 0) return;
    try out_file().writeAll("\nLeft by an older version of lh and no longer used (safe to remove):\n");
    try out_file().writeAll(found.items);
}

// ── Hooks installation (with JSON merge) ───────────────────────────

const HooksResult = enum { installed, merged, manual };

fn installHooks(allocator: std.mem.Allocator) !HooksResult {
    try std.fs.cwd().makePath(".claude");

    const existing = std.fs.cwd().readFileAlloc(allocator, settings_path, 65536) catch {
        try std.fs.cwd().writeFile(.{ .sub_path = settings_path, .data = hooks_template });
        return .installed;
    };
    defer allocator.free(existing);

    var parsed = std.json.parseFromSlice(std.json.Value, allocator, existing, .{}) catch {
        try std.fs.cwd().writeFile(.{ .sub_path = settings_path ++ ".lh-new", .data = hooks_template });
        return .manual;
    };
    defer parsed.deinit();

    var tmpl_parsed = std.json.parseFromSlice(std.json.Value, allocator, hooks_template, .{}) catch return .manual;
    defer tmpl_parsed.deinit();

    const arena_alloc = parsed.arena.allocator();
    try mergeSettingsJson(arena_alloc, &parsed.value, tmpl_parsed.value);

    var output: std.ArrayListUnmanaged(u8) = .empty;
    defer output.deinit(allocator);
    try writeJsonValue(allocator, &output, parsed.value, 0);
    try output.append(allocator, '\n');

    try std.fs.cwd().writeFile(.{ .sub_path = settings_path, .data = output.items });
    return .merged;
}

// ── Commands installation ──────────────────────────────────────────

fn installCommands() !void {
    try std.fs.cwd().makePath(commands_dir);
    try std.fs.cwd().writeFile(.{ .sub_path = commands_dir ++ "/lh-review.md", .data = review_cmd_template });
    try std.fs.cwd().writeFile(.{ .sub_path = commands_dir ++ "/lh-issue.md", .data = issue_cmd_template });
    try std.fs.cwd().writeFile(.{ .sub_path = commands_dir ++ "/lh-status.md", .data = status_cmd_template });
    try std.fs.cwd().writeFile(.{ .sub_path = commands_dir ++ "/lh-work.md", .data = work_cmd_template });
}

// ── Hook scripts installation ──────────────────────────────────────

fn installHookScripts() !void {
    try std.fs.cwd().makePath(hook_scripts_dir);

    const scripts = .{
        .{ hook_scripts_dir ++ "/check-deny.sh", check_deny_script },
        .{ hook_scripts_dir ++ "/log-permission.sh", log_permission_script },
    };

    inline for (scripts) |entry| {
        const sub_path = entry[0];
        const content = entry[1];

        try std.fs.cwd().writeFile(.{ .sub_path = sub_path, .data = content });

        // chmod +x (0o755)
        const file = try std.fs.cwd().openFile(sub_path, .{});
        defer file.close();
        try file.chmod(0o755);
    }
}

// ── Prompts installation ───────────────────────────────────────────

const prompts_marker = "## localhub";

fn installPrompts(allocator: std.mem.Allocator) !bool {
    const existing = std.fs.cwd().readFileAlloc(allocator, claude_md_path, 65536) catch {
        try std.fs.cwd().writeFile(.{ .sub_path = claude_md_path, .data = prompts_template });
        return true;
    };
    defer allocator.free(existing);

    if (std.mem.indexOf(u8, existing, prompts_marker) != null) {
        return false;
    }

    const file = try std.fs.cwd().openFile(claude_md_path, .{ .mode = .read_write });
    defer file.close();
    try file.seekFromEnd(0);

    if (existing.len > 0 and existing[existing.len - 1] != '\n') {
        try file.writeAll("\n");
    }
    try file.writeAll("\n");
    try file.writeAll(prompts_template);
    return true;
}

// ── JSON merge helpers ─────────────────────────────────────────────

fn mergeSettingsJson(allocator: std.mem.Allocator, existing: *std.json.Value, template: std.json.Value) !void {
    if (existing.* != .object or template != .object) return;

    if (template.object.get("permissions")) |tmpl_perms| {
        if (tmpl_perms == .object) {
            if (tmpl_perms.object.get("allow")) |tmpl_allow| {
                if (tmpl_allow == .array) {
                    try mergePermAllow(allocator, &existing.object, tmpl_allow.array);
                }
            }
        }
    }

    if (template.object.get("hooks")) |tmpl_hooks| {
        if (tmpl_hooks == .object) {
            try mergeHooksObj(allocator, &existing.object, tmpl_hooks.object);
        }
    }
}

fn mergePermAllow(
    allocator: std.mem.Allocator,
    root: *std.json.ObjectMap,
    tmpl_arr: std.json.Array,
) !void {
    const gop_perms = try root.getOrPut("permissions");
    if (!gop_perms.found_existing) {
        gop_perms.value_ptr.* = .{ .object = std.json.ObjectMap.init(allocator) };
    }
    if (gop_perms.value_ptr.* != .object) return;

    const gop_allow = try gop_perms.value_ptr.object.getOrPut("allow");
    if (!gop_allow.found_existing) {
        gop_allow.value_ptr.* = .{ .array = std.json.Array.init(allocator) };
    }
    if (gop_allow.value_ptr.* != .array) return;

    for (tmpl_arr.items) |item| {
        if (item != .string) continue;
        if (!arrayContainsString(&gop_allow.value_ptr.array, item.string)) {
            try gop_allow.value_ptr.array.append(item);
        }
    }
}

fn mergeHooksObj(
    allocator: std.mem.Allocator,
    root: *std.json.ObjectMap,
    tmpl_hooks: std.json.ObjectMap,
) !void {
    const gop_hooks = try root.getOrPut("hooks");
    if (!gop_hooks.found_existing) {
        gop_hooks.value_ptr.* = .{ .object = std.json.ObjectMap.init(allocator) };
    }
    if (gop_hooks.value_ptr.* != .object) return;

    var iter = tmpl_hooks.iterator();
    while (iter.next()) |entry| {
        const event_name = entry.key_ptr.*;
        if (entry.value_ptr.* != .array) continue;
        const tmpl_hooks_arr = entry.value_ptr.array;

        const gop_event = try gop_hooks.value_ptr.object.getOrPut(event_name);
        if (!gop_event.found_existing) {
            gop_event.value_ptr.* = .{ .array = std.json.Array.init(allocator) };
        }
        if (gop_event.value_ptr.* != .array) continue;

        // Remove old-format entries (no "hooks" array = invalid in new Claude Code)
        removeOldFormatEntries(&gop_event.value_ptr.array);
        removeLegacyHooks(&gop_event.value_ptr.array);

        for (tmpl_hooks_arr.items) |hook_entry| {
            if (!hookEntryExists(&gop_event.value_ptr.array, hook_entry)) {
                try gop_event.value_ptr.array.append(hook_entry);
            }
        }
    }
}

fn removeOldFormatEntries(arr: *std.json.Array) void {
    // Remove entries that have "command" at top level but no "hooks" array
    // (old format that Claude Code no longer accepts)
    var i: usize = 0;
    while (i < arr.items.len) {
        const item = arr.items[i];
        if (item == .object and item.object.get("hooks") == null and item.object.get("command") != null) {
            _ = arr.orderedRemove(i);
        } else {
            i += 1;
        }
    }
}

fn removeLegacyHooks(arr: *std.json.Array) void {
    var i: usize = 0;
    while (i < arr.items.len) {
        const group = arr.items[i];
        const inner = if (group == .object) group.object.getPtr("hooks") else null;
        if (inner) |hooks| {
            if (hooks.* == .array) {
                var j: usize = 0;
                while (j < hooks.array.items.len) {
                    if (isLegacyHook(hooks.array.items[j])) {
                        _ = hooks.array.orderedRemove(j);
                    } else {
                        j += 1;
                    }
                }
                if (hooks.array.items.len == 0) {
                    _ = arr.orderedRemove(i);
                    continue;
                }
            }
        }
        i += 1;
    }
}

fn isLegacyHook(hook: std.json.Value) bool {
    if (hook != .object) return false;
    const cmd = hook.object.get("command") orelse return false;
    if (cmd != .string) return false;
    for (legacy_hook_commands) |legacy| {
        if (std.mem.eql(u8, cmd.string, legacy)) return true;
    }
    return false;
}

fn arrayContainsString(arr: *const std.json.Array, needle: []const u8) bool {
    for (arr.items) |item| {
        if (item == .string and std.mem.eql(u8, item.string, needle)) return true;
    }
    return false;
}

fn hookEntryExists(arr: *const std.json.Array, hook: std.json.Value) bool {
    if (hook != .object) return false;

    // New format: matcher group with inner hooks array
    const inner_hooks = hook.object.get("hooks") orelse return false;
    if (inner_hooks != .array) return false;

    for (inner_hooks.array.items) |inner| {
        if (inner != .object) continue;
        const cmd = inner.object.get("command") orelse continue;
        if (cmd != .string) continue;

        // Check if this command already exists in any existing matcher group
        for (arr.items) |existing_group| {
            if (existing_group != .object) continue;
            const existing_inner = existing_group.object.get("hooks") orelse continue;
            if (existing_inner != .array) continue;
            for (existing_inner.array.items) |existing_hook| {
                if (existing_hook != .object) continue;
                const existing_cmd = existing_hook.object.get("command") orelse continue;
                if (existing_cmd == .string and std.mem.eql(u8, existing_cmd.string, cmd.string)) return true;
            }
        }
    }

    return false;
}

// ── JSON serialization ─────────────────────────────────────────────

fn writeJsonValue(allocator: std.mem.Allocator, buf: *std.ArrayListUnmanaged(u8), value: std.json.Value, indent: u32) !void {
    switch (value) {
        .null => try buf.appendSlice(allocator, "null"),
        .bool => |b| try buf.appendSlice(allocator, if (b) "true" else "false"),
        .integer => |i| {
            var num_buf: [20]u8 = undefined;
            const s = std.fmt.bufPrint(&num_buf, "{d}", .{i}) catch "0";
            try buf.appendSlice(allocator, s);
        },
        .float => |f| {
            var num_buf: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&num_buf, "{d}", .{f}) catch "0";
            try buf.appendSlice(allocator, s);
        },
        .number_string => |s| try buf.appendSlice(allocator, s),
        .string => |s| try writeJsonString(allocator, buf, s),
        .array => |arr| {
            if (arr.items.len == 0) {
                try buf.appendSlice(allocator, "[]");
                return;
            }
            try buf.appendSlice(allocator, "[\n");
            for (arr.items, 0..) |item, idx| {
                try writeIndent(allocator, buf, indent + 1);
                try writeJsonValue(allocator, buf, item, indent + 1);
                if (idx < arr.items.len - 1) try buf.append(allocator, ',');
                try buf.append(allocator, '\n');
            }
            try writeIndent(allocator, buf, indent);
            try buf.append(allocator, ']');
        },
        .object => |obj| {
            if (obj.count() == 0) {
                try buf.appendSlice(allocator, "{}");
                return;
            }
            try buf.appendSlice(allocator, "{\n");
            var it = obj.iterator();
            var idx: usize = 0;
            const count = obj.count();
            while (it.next()) |entry| {
                try writeIndent(allocator, buf, indent + 1);
                try writeJsonString(allocator, buf, entry.key_ptr.*);
                try buf.appendSlice(allocator, ": ");
                try writeJsonValue(allocator, buf, entry.value_ptr.*, indent + 1);
                if (idx < count - 1) try buf.append(allocator, ',');
                try buf.append(allocator, '\n');
                idx += 1;
            }
            try writeIndent(allocator, buf, indent);
            try buf.append(allocator, '}');
        },
    }
}

fn writeJsonString(allocator: std.mem.Allocator, buf: *std.ArrayListUnmanaged(u8), s: []const u8) !void {
    try buf.append(allocator, '"');
    for (s) |c| {
        switch (c) {
            '"' => try buf.appendSlice(allocator, "\\\""),
            '\\' => try buf.appendSlice(allocator, "\\\\"),
            '\n' => try buf.appendSlice(allocator, "\\n"),
            '\r' => try buf.appendSlice(allocator, "\\r"),
            '\t' => try buf.appendSlice(allocator, "\\t"),
            else => try buf.append(allocator, c),
        }
    }
    try buf.append(allocator, '"');
}

fn writeIndent(allocator: std.mem.Allocator, buf: *std.ArrayListUnmanaged(u8), level: u32) !void {
    var i: u32 = 0;
    while (i < level) : (i += 1) {
        try buf.appendSlice(allocator, "  ");
    }
}
