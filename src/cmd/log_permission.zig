//! PermissionRequest hook: log each permission prompt, so you can see which
//! allow rules to add. The log is .localhub/hooks/permission.log; commands are
//! cut to one short line, and the file is trimmed when it grows too large.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const date = @import("../lib/date.zig");
const files = @import("../lib/files.zig");
const paths = @import("../lib/paths.zig");

pub const log_path = paths.localhub_dir ++ "/hooks/permission.log";
const max_log_bytes = 256 * 1024;
const max_command_len = 200;
/// The program name in Bash(<name>:*); a longer first word is cut.
const max_prefix_len = 40;

/// Errors are ignored so the hook never gets in Claude Code's way.
pub fn run(gpa: Allocator, io: Io, args: []const [:0]const u8) !void {
    _ = args;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    record(arena_state.allocator(), io) catch {};
}

fn record(arena: Allocator, io: Io) !void {
    var buf: [4096]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &buf);
    const input = try reader.interface.allocRemaining(arena, .limited(4 << 20));

    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, input, .{});
    if (value != .object) return;
    const tool_name = value.object.get("tool_name") orelse return;
    if (tool_name != .string) return;

    var command: ?[]const u8 = null;
    if (value.object.get("tool_input")) |tool_input| {
        if (tool_input == .object) {
            if (tool_input.object.get("command")) |c| {
                if (c == .string) command = c.string;
            }
        }
    }

    var line: std.ArrayList(u8) = .empty;
    try line.print(arena, "{s} ", .{&date.timestamp(arena, io)});
    try formatEntry(arena, &line, tool_name.string, command);
    try line.append(arena, '\n');

    try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(log_path) orelse ".");
    try files.appendOrCreate(io, log_path, line.items);
    try trim(arena, io);
}

/// "Bash(git:*) | git status" or "Edit | (no command)".
fn formatEntry(arena: Allocator, line: *std.ArrayList(u8), tool: []const u8, command: ?[]const u8) !void {
    const cmd = command orelse {
        try line.print(arena, "{s} | (no command)", .{tool});
        return;
    };
    const trimmed = std.mem.trim(u8, cmd, " \t\r\n");
    const word_end = std.mem.findAny(u8, trimmed, " \t\r\n") orelse trimmed.len;
    const first = trimmed[0..@min(word_end, max_prefix_len)];
    try line.print(arena, "{s}({s}:*) | ", .{ tool, first });

    // One line, cut short: a long command may carry tokens or other secrets.
    const shown = trimmed[0..@min(trimmed.len, max_command_len)];
    for (shown) |c| try line.append(arena, if (c == '\n' or c == '\r' or c == '\t') ' ' else c);
    if (trimmed.len > max_command_len) try line.appendSlice(arena, " ...");
}

/// Keep the newer half when the log passes max_log_bytes.
fn trim(arena: Allocator, io: Io) !void {
    const content = try files.readOptional(io, arena, log_path, max_log_bytes * 4) orelse return;
    if (content.len <= max_log_bytes) return;
    const cut = content.len - max_log_bytes / 2;
    const start = (std.mem.findScalarPos(u8, content, cut, '\n') orelse return) + 1;
    try files.writeAtomic(io, log_path, content[start..]);
}

test formatEntry {
    const a = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var line: std.ArrayList(u8) = .empty;
    try formatEntry(arena, &line, "Bash", "  git status\n--short");
    try std.testing.expectEqualStrings("Bash(git:*) | git status --short", line.items);

    line.clearRetainingCapacity();
    try formatEntry(arena, &line, "Edit", null);
    try std.testing.expectEqualStrings("Edit | (no command)", line.items);

    line.clearRetainingCapacity();
    const long: [max_command_len + 10]u8 = @splat('x');
    try formatEntry(arena, &line, "Bash", &long);
    try std.testing.expect(std.mem.endsWith(u8, line.items, " ..."));
    try std.testing.expect(line.items.len <= max_command_len + max_prefix_len + "Bash(:*) |  ...".len);
}
