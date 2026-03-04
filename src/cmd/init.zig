const std = @import("std");
const config = @import("../lib/config.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

// Embedded resources for Claude Code setup
const hooks_template = @embedFile("../resources/hooks.json");
const review_cmd_template = @embedFile("../resources/lh-review.md");
const issue_cmd_template = @embedFile("../resources/lh-issue.md");
const status_cmd_template = @embedFile("../resources/lh-status.md");
const work_cmd_template = @embedFile("../resources/lh-work.md");
const prompts_template = @embedFile("../resources/claude-md-section.md");

const out_file = std.fs.File.stdout;
const err_file = std.fs.File.stderr;

pub fn run(allocator: std.mem.Allocator, args: []const [:0]const u8) !void {
    // Check if already initialized
    if (std.fs.cwd().statFile(paths.localhub_dir)) |stat| {
        if (stat.kind == .directory) {
            try err_file().writeAll("[lh] error: .localhub/ already exists\n");
            std.process.exit(1);
        }
    } else |_| {}

    // Determine repository name: use arg or infer from cwd
    const repo_name: []const u8 = if (args.len > 0)
        args[0]
    else
        inferRepoName(allocator) catch "project";

    // Create directory structure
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
        try std.fs.cwd().makePath(dir);
    }

    // Write config
    try config.write(paths.localhub_dir ++ "/config", .{
        .repository_name = repo_name,
        .version = "0.1.0",
        .next_issue_id = 1,
        .next_review_id = 1,
    });

    // Write .localhub/.gitignore
    try std.fs.cwd().writeFile(.{
        .sub_path = paths.localhub_dir ++ "/.gitignore",
        .data = "cache/\ntmp/\n*.lock\n",
    });

    // Write empty patterns.jsonl
    try std.fs.cwd().writeFile(.{
        .sub_path = paths.localhub_dir ++ "/memory/patterns.jsonl",
        .data = "",
    });

    // Initialize bare repo
    var bare_result = try git.run(allocator, &.{ "init", "--bare", paths.localhub_dir ++ "/local.git" });
    defer bare_result.deinit(allocator);
    if (!bare_result.success()) {
        try err_file().writeAll("[lh] error: failed to create bare repo\n");
        std.process.exit(1);
    }

    // Add remote "local"
    var remote_result = try git.run(allocator, &.{ "remote", "add", "local", paths.localhub_dir ++ "/local.git" });
    defer remote_result.deinit(allocator);

    // Push current branch to local
    var push_result = try git.run(allocator, &.{ "push", "local", "HEAD" });
    defer push_result.deinit(allocator);

    // Append .localhub/ to project .gitignore
    try appendToGitignore();

    // Print success
    var buf: [1024]u8 = undefined;
    var w = out_file().writer(&buf);
    try w.interface.print(
        \\[localhub] Initialized .localhub/ for {s}
        \\  Bare repo: .localhub/local.git/ (remote "local")
        \\  Issues:    .localhub/issues/{{open,closed}}/
        \\  Reviews:   .localhub/reviews/{{active,done}}/
        \\  Memory:    .localhub/memory/patterns.jsonl
        \\
    , .{repo_name});
    try w.interface.flush();

    // Interactive Claude Code setup
    try out_file().writeAll("\n");
    try setupClaudeConfigs(allocator);

    try out_file().writeAll("\nNext steps:\n  lh issue create \"Your first issue\"\n  lh status\n");
}

// ── Interactive setup ──────────────────────────────────────────────

fn setupClaudeConfigs(allocator: std.mem.Allocator) !void {
    // Hooks
    if (try confirm("Install hooks to .claude/settings.local.json?")) {
        const merged = try installHooks(allocator);
        if (merged) {
            try out_file().writeAll("  Merged hooks into existing settings\n");
        } else {
            try out_file().writeAll("  Installed hooks\n");
        }
    } else {
        try out_file().writeAll("  Skipped hooks (run `lh generate hooks` to get template)\n");
    }

    // Slash commands
    if (try confirm("Install slash commands to .claude/commands/?")) {
        try installCommands();
        try out_file().writeAll("  Installed slash commands (lh-review, lh-issue, lh-status, lh-work)\n");
    } else {
        try out_file().writeAll("  Skipped commands (run `lh generate commands` to see templates)\n");
    }

    // CLAUDE.md section
    if (try confirm("Append localhub section to CLAUDE.md?")) {
        const added = try installPrompts(allocator);
        if (added) {
            try out_file().writeAll("  Installed CLAUDE.md section\n");
        } else {
            try out_file().writeAll("  CLAUDE.md section already present\n");
        }
    } else {
        try out_file().writeAll("  Skipped CLAUDE.md (run `lh generate prompts` to see template)\n");
    }
}

fn confirm(prompt: []const u8) !bool {
    var obuf: [256]u8 = undefined;
    var w = out_file().writer(&obuf);
    try w.interface.print("{s} [Y/n] ", .{prompt});
    try w.interface.flush();

    // Read one line from stdin (byte-by-byte to not consume extra lines)
    const in = std.fs.File.stdin();
    var buf: [64]u8 = undefined;
    var i: usize = 0;
    while (i < buf.len) {
        const n = in.read(buf[i .. i + 1]) catch return true;
        if (n == 0) break;
        if (buf[i] == '\n') break;
        i += 1;
    }
    if (i == 0) return true;
    return buf[0] == 'Y' or buf[0] == 'y';
}

// ── Hooks installation (with JSON merge) ───────────────────────────

fn installHooks(allocator: std.mem.Allocator) !bool {
    try std.fs.cwd().makePath(".claude");
    const settings_path = ".claude/settings.local.json";

    // Try to read existing file
    const existing = std.fs.cwd().readFileAlloc(allocator, settings_path, 65536) catch {
        // No existing file - write template directly
        try std.fs.cwd().writeFile(.{ .sub_path = settings_path, .data = hooks_template });
        return false;
    };
    defer allocator.free(existing);

    // Check if already installed
    if (std.mem.indexOf(u8, existing, "Bash(lh:*)") != null and
        std.mem.indexOf(u8, existing, "lh track") != null)
    {
        try out_file().writeAll("  Hooks already installed\n");
        return false;
    }

    // Parse existing JSON
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, existing, .{}) catch {
        // Can't parse existing file - write alongside
        try std.fs.cwd().writeFile(.{ .sub_path = ".claude/settings.local.json.lh-new", .data = hooks_template });
        try out_file().writeAll("  Could not parse existing settings.local.json\n");
        try out_file().writeAll("  Wrote .claude/settings.local.json.lh-new - please merge manually\n");
        return false;
    };
    defer parsed.deinit();

    // Parse template
    var tmpl_parsed = std.json.parseFromSlice(std.json.Value, allocator, hooks_template, .{}) catch return false;
    defer tmpl_parsed.deinit();

    // Merge template into existing (use arena allocator so memory is freed with parsed)
    const arena_alloc = parsed.arena.allocator();
    try mergeSettingsJson(arena_alloc, &parsed.value, tmpl_parsed.value);

    // Serialize merged result
    var output: std.ArrayListUnmanaged(u8) = .empty;
    defer output.deinit(allocator);
    try writeJsonValue(allocator, &output, parsed.value, 0);
    try output.append(allocator, '\n');

    try std.fs.cwd().writeFile(.{ .sub_path = settings_path, .data = output.items });
    return true;
}

// ── Commands installation ──────────────────────────────────────────

fn installCommands() !void {
    try std.fs.cwd().makePath(".claude/commands");
    try std.fs.cwd().writeFile(.{ .sub_path = ".claude/commands/lh-review.md", .data = review_cmd_template });
    try std.fs.cwd().writeFile(.{ .sub_path = ".claude/commands/lh-issue.md", .data = issue_cmd_template });
    try std.fs.cwd().writeFile(.{ .sub_path = ".claude/commands/lh-status.md", .data = status_cmd_template });
    try std.fs.cwd().writeFile(.{ .sub_path = ".claude/commands/lh-work.md", .data = work_cmd_template });
}

// ── Prompts installation ───────────────────────────────────────────

fn installPrompts(allocator: std.mem.Allocator) !bool {
    const marker = "## localhub";

    const existing = std.fs.cwd().readFileAlloc(allocator, "CLAUDE.md", 65536) catch {
        // No CLAUDE.md - create it
        try std.fs.cwd().writeFile(.{ .sub_path = "CLAUDE.md", .data = prompts_template });
        return true;
    };
    defer allocator.free(existing);

    // Already present?
    if (std.mem.indexOf(u8, existing, marker) != null) {
        return false;
    }

    // Append
    const file = try std.fs.cwd().openFile("CLAUDE.md", .{ .mode = .read_write });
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

    // Merge permissions.allow
    if (template.object.get("permissions")) |tmpl_perms| {
        if (tmpl_perms == .object) {
            if (tmpl_perms.object.get("allow")) |tmpl_allow| {
                if (tmpl_allow == .array) {
                    try mergePermAllow(allocator, &existing.object, tmpl_allow.array);
                }
            }
        }
    }

    // Merge hooks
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
    // Get or create permissions object
    const gop_perms = try root.getOrPut("permissions");
    if (!gop_perms.found_existing) {
        gop_perms.value_ptr.* = .{ .object = std.json.ObjectMap.init(allocator) };
    }
    if (gop_perms.value_ptr.* != .object) return;

    // Get or create allow array
    const gop_allow = try gop_perms.value_ptr.object.getOrPut("allow");
    if (!gop_allow.found_existing) {
        gop_allow.value_ptr.* = .{ .array = std.json.Array.init(allocator) };
    }
    if (gop_allow.value_ptr.* != .array) return;

    // Add entries that don't exist yet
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
    // Get or create hooks object
    const gop_hooks = try root.getOrPut("hooks");
    if (!gop_hooks.found_existing) {
        gop_hooks.value_ptr.* = .{ .object = std.json.ObjectMap.init(allocator) };
    }
    if (gop_hooks.value_ptr.* != .object) return;

    // Merge each hook event type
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

        // Add hook entries whose "command" field doesn't already exist
        for (tmpl_hooks_arr.items) |hook_entry| {
            if (!hookEntryExists(&gop_event.value_ptr.array, hook_entry)) {
                try gop_event.value_ptr.array.append(hook_entry);
            }
        }
    }
}

fn arrayContainsString(arr: *const std.json.Array, needle: []const u8) bool {
    for (arr.items) |item| {
        if (item == .string and std.mem.eql(u8, item.string, needle)) return true;
    }
    return false;
}

fn hookEntryExists(arr: *const std.json.Array, hook: std.json.Value) bool {
    if (hook != .object) return false;
    const cmd = hook.object.get("command") orelse return false;
    if (cmd != .string) return false;

    for (arr.items) |item| {
        if (item != .object) continue;
        const existing_cmd = item.object.get("command") orelse continue;
        if (existing_cmd == .string and std.mem.eql(u8, existing_cmd.string, cmd.string)) return true;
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

// ── Existing helpers ───────────────────────────────────────────────

fn inferRepoName(allocator: std.mem.Allocator) ![]const u8 {
    const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(cwd);
    return std.fs.path.basename(cwd);
}

fn appendToGitignore() !void {
    const entry = ".localhub/\n";

    // Read existing .gitignore (may not exist)
    const existing = std.fs.cwd().readFileAlloc(std.heap.page_allocator, ".gitignore", 65536) catch {
        // No .gitignore - create it
        try std.fs.cwd().writeFile(.{ .sub_path = ".gitignore", .data = entry });
        return;
    };
    defer std.heap.page_allocator.free(existing);

    // Check if .localhub/ is already listed
    if (std.mem.indexOf(u8, existing, ".localhub/") != null) return;

    // Append to existing file
    const file = try std.fs.cwd().openFile(".gitignore", .{ .mode = .read_write });
    defer file.close();

    try file.seekFromEnd(0);

    // Add newline if file doesn't end with one
    if (existing.len > 0 and existing[existing.len - 1] != '\n') {
        try file.writeAll("\n");
    }
    try file.writeAll(entry);
}
