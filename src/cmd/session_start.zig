//! `lh hook session-start`: the SessionStart hook that tells a Claude Code
//! session how to use lh, and the policy of the project.

const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const policy = @import("../lib/policy.zig");

const Allocator = std.mem.Allocator;

pub const usage_text = @embedFile("../resources/session-start.md");

pub const usage =
    \\Usage: lh hook session-start
    \\
    \\SessionStart hook: give the Claude Code session how to use lh and the policy
    \\of the project, in up to 10,000 characters. A policy that does not fit is
    \\cut, with a note to read all of it with `lh policy`.
    \\
;

/// What Claude Code takes from a hook, in characters as JavaScript counts them.
pub const max_length = 10_000;
const policy_heading = "\n## 方針の本文\n\n";
const cut_note = "\n\n（方針はここで切れている。全文は `lh policy` で読む）\n";

/// Errors are ignored so the hook never gets in Claude Code's way.
pub fn run(arena: Allocator, io: Io) void {
    tell(arena, io) catch return;
}

fn tell(arena: Allocator, io: Io) !void {
    const context = try compose(arena, usage_text, try policy.read(arena, io), max_length);
    const output = .{ .hookSpecificOutput = .{
        .hookEventName = "SessionStart",
        .additionalContext = context,
    } };
    try cli.write(io, try std.json.Stringify.valueAlloc(arena, output, .{}));
    try cli.write(io, "\n");
}

/// The usage, then as much of the policy as fits in `max` characters.
pub fn compose(arena: Allocator, usage_part: []const u8, policy_text: []const u8, max: usize) ![]const u8 {
    if (policy_text.len == 0) return usage_part;
    const whole = try std.mem.concat(arena, u8, &.{ usage_part, policy_heading, policy_text });
    if (length(whole) <= max) return whole;
    const room = max -| length(usage_part) -| length(policy_heading) -| length(cut_note);
    return std.mem.concat(arena, u8, &.{ usage_part, policy_heading, prefix(policy_text, room), cut_note });
}

/// The number of UTF-16 code units, as JavaScript counts the length of a string.
fn length(text: []const u8) usize {
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| n += if (c > 0xFFFF) 2 else 1;
    return n;
}

/// The longest start of `text` of at most `max` characters, cut between characters.
fn prefix(text: []const u8, max: usize) []const u8 {
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (true) {
        const end = it.i;
        const c = it.nextCodepoint() orelse return text;
        n += if (c > 0xFFFF) 2 else 1;
        if (n > max) return text[0..end];
    }
}

test compose {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("use", try compose(arena, "use", "", 100));
    try std.testing.expectEqualStrings("use" ++ policy_heading ++ "rules", try compose(arena, "use", "rules", 100));

    const max = length("use" ++ policy_heading ++ cut_note) + 3;
    const cut = try compose(arena, "use", "方針あ" ++ cut_note, max);
    try std.testing.expectEqualStrings("use" ++ policy_heading ++ "方針あ" ++ cut_note, cut);
    try std.testing.expectEqual(max, length(cut));
}

test length {
    try std.testing.expectEqual(4, length("a方😀"));
    try std.testing.expectEqualStrings("a方", prefix("a方😀", 3));
    try std.testing.expectEqualStrings("a方😀", prefix("a方😀", 4));
}
