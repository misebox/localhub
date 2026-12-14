//! Tell a Claude Code session that a review it started was cancelled.
//!
//! `record` (PostToolUse hook on Bash) notes which reviews a session started,
//! from the output of `lh review start`. `check` (PreToolUse hook on every
//! tool) denies the session's next tool call once a review it started was
//! cancelled, with the reason, so Claude stops working on it. Each
//! cancellation is told once; other sessions are not affected.
//!
//! Both run as hooks: errors are ignored, so a failure never blocks Claude Code.

const std = @import("std");
const Io = std.Io;
const files = @import("../lib/files.zig");
const issues = @import("../lib/issues.zig");
const paths = @import("../lib/paths.zig");

const lh = paths.localhub_dir;
const sessions_dir = lh ++ "/tmp/review-sessions";

pub const usage =
    \\Usage: lh review-watch record|check
    \\
    \\Hooks that tell a Claude Code session when a review it started is cancelled.
    \\  record  PostToolUse hook on Bash: note the review `lh review start` started
    \\  check   PreToolUse hook: once a noted review is cancelled, deny the next
    \\          tool call with the reason
    \\Both read the hook JSON from stdin.
    \\
;

pub fn run(gpa: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    if (args.len != 1) return;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const input = readInput(arena, io) catch return;
    if (std.mem.eql(u8, args[0], "record")) {
        record(arena, io, input) catch return;
    } else if (std.mem.eql(u8, args[0], "check")) {
        check(arena, io, input) catch return;
    }
}

const Input = struct {
    session: []const u8,
    value: std.json.Value,
};

fn readInput(arena: std.mem.Allocator, io: Io) !Input {
    var buf: [4096]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &buf);
    const text = try reader.interface.allocRemaining(arena, .limited(16 << 20));
    const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{});
    if (value != .object) return error.InvalidHookInput;
    const session = value.object.get("session_id") orelse return error.InvalidHookInput;
    if (session != .string or !isSafeName(session.string)) return error.InvalidHookInput;
    return .{ .session = session.string, .value = value };
}

/// The session id names a file: letters, digits, '-' and '_' only.
fn isSafeName(name: []const u8) bool {
    if (name.len == 0 or name.len > 128) return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    }
    return true;
}

fn sessionFile(arena: std.mem.Allocator, session: []const u8) ![]u8 {
    return std.fmt.allocPrint(arena, "{s}/{s}", .{ sessions_dir, session });
}

fn record(arena: std.mem.Allocator, io: Io, input: Input) !void {
    const response = input.value.object.get("tool_response") orelse return;
    const stdout: []const u8 = switch (response) {
        .string => |s| s,
        .object => |o| if (o.get("stdout")) |s| (if (s == .string) s.string else return) else return,
        else => return,
    };

    const path = try sessionFile(arena, input.session);
    if (reviewId(stdout, "Started review #")) |id| {
        try Io.Dir.cwd().createDirPath(io, sessions_dir);
        try files.appendOrCreate(io, path, try std.fmt.allocPrint(arena, "{s}\n", .{id}));
    }
    // Cancelled by this session itself: nothing to tell it.
    if (reviewId(stdout, "Cancelled review #")) |id| try writeIds(arena, io, path, try without(arena, io, path, id));
}

/// "003" from "...Started review #003 for issue #1..." with prefix "Started review #".
fn reviewId(text: []const u8, prefix: []const u8) ?[]const u8 {
    const at = std.mem.find(u8, text, prefix) orelse return null;
    const start = at + prefix.len;
    var end = start;
    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
    return if (end > start) text[start..end] else null;
}

test reviewId {
    try std.testing.expectEqualStrings("003", reviewId("Started review #003 for issue #1\n", "Started review #") orelse "");
    try std.testing.expect(reviewId("Started review #x", "Started review #") == null);
    try std.testing.expect(reviewId("nothing", "Started review #") == null);
}

/// The ids in the session file except `id`.
fn without(arena: std.mem.Allocator, io: Io, path: []const u8, id: []const u8) ![]const []const u8 {
    var kept: std.ArrayList([]const u8) = .empty;
    const content = try files.readOptional(io, arena, path, 1 << 16) orelse return kept.items;
    var it = std.mem.tokenizeScalar(u8, content, '\n');
    while (it.next()) |line| {
        if (!std.mem.eql(u8, line, id)) try kept.append(arena, line);
    }
    return kept.items;
}

fn writeIds(arena: std.mem.Allocator, io: Io, path: []const u8, ids: []const []const u8) !void {
    if (ids.len == 0) {
        Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        return;
    }
    var out: std.ArrayList(u8) = .empty;
    for (ids) |id| try out.print(arena, "{s}\n", .{id});
    try files.writeAtomic(io, path, out.items);
}

fn check(arena: std.mem.Allocator, io: Io, input: Input) !void {
    const path = try sessionFile(arena, input.session);
    const content = try files.readOptional(io, arena, path, 1 << 16) orelse return;

    var kept: std.ArrayList([]const u8) = .empty;
    var finished = false;
    var cancelled: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, content, '\n');
    while (it.next()) |id| {
        const active = try std.fmt.allocPrint(arena, "{s}/reviews/active/{s}", .{ lh, id });
        if (files.exists(io, active)) {
            try kept.append(arena, id);
            continue;
        }
        finished = true;
        // Finished: tell the session only if it was cancelled.
        const summary_path = try std.fmt.allocPrint(arena, "{s}/reviews/done/{s}/summary.md", .{ lh, id });
        const summary = try files.readOptional(io, arena, summary_path, 1 << 16) orelse continue;
        const verdict = issues.frontmatterField(summary, "verdict") orelse continue;
        if (!std.mem.eql(u8, verdict, "cancelled")) continue;
        if (cancelled.items.len > 0) try cancelled.appendSlice(arena, ", ");
        try cancelled.print(arena, "#{s}", .{id});
    }
    if (finished) try writeIds(arena, io, path, kept.items);
    if (cancelled.items.len == 0) return;

    const reason = try std.fmt.allocPrint(arena,
        "Review {s} was cancelled with `lh review cancel`. Stop working on it: do not add findings or a verdict. Tell the user it was cancelled and what you had done.",
        .{cancelled.items});
    const output = try std.json.Stringify.valueAlloc(arena, .{
        .hookSpecificOutput = .{
            .hookEventName = "PreToolUse",
            .permissionDecision = "deny",
            .permissionDecisionReason = reason,
        },
    }, .{});
    var file = Io.File.stdout();
    try file.writeStreamingAll(io, output);
    try file.writeStreamingAll(io, "\n");
}
