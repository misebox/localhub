const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");

/// The guide: an introduction, then one "## topic: ..." section per task.
const guide = @embedFile("../resources/guide.md");

/// The "## <topic>:" sections of the guide, in order.
const topics = "setup, plan, work, review, parallel, tips, commands, settings, policy, remember, scratch, safety, data, remove";

pub const usage =
    \\Usage: lh guide [<topic>]
    \\
    \\Show the guide: how to use lh, task by task. With <topic>, show only that
    \\section. For every option of a command, see `lh <command> --help`.
    \\
    \\Topics:
++ topics ++ "\n";

pub fn run(io: Io, args: []const [:0]const u8) !void {
    if (args.len == 0) return cli.write(io, guide);
    if (args.len > 1) cli.fail(io, "usage: lh guide [<topic>]", .{});
    const text = section(guide, args[0]) orelse
        cli.fail(io, "unknown topic: {s} (topics: " ++ topics ++ ")", .{args[0]});
    try cli.write(io, text);
}

/// The section of `doc` that starts with "## <topic>:", up to the next "## ".
fn section(doc: []const u8, topic: []const u8) ?[]const u8 {
    var pos: usize = 0;
    while (std.mem.findPos(u8, doc, pos, "\n## ")) |at| {
        const start = at + 1;
        const heading = doc[start + 3 ..];
        if (std.mem.startsWith(u8, heading, topic) and heading.len > topic.len and heading[topic.len] == ':') {
            const end = if (std.mem.findPos(u8, doc, start, "\n## ")) |next| next + 1 else doc.len;
            return doc[start..end];
        }
        pos = start;
    }
    return null;
}

test section {
    const doc = "# t\n\n## a: first\nA\n\n## ab: second\nB\n";
    try std.testing.expectEqualStrings("## a: first\nA\n\n", section(doc, "a") orelse return error.TestUnexpectedResult);
    try std.testing.expectEqualStrings("## ab: second\nB\n", section(doc, "ab") orelse return error.TestUnexpectedResult);
    try std.testing.expect(section(doc, "b") == null);
}

test "the tips section names the commands for each habit" {
    const tips = section(guide, "tips") orelse return error.TestUnexpectedResult;
    for ([_][]const u8{ "--add-label", "--add-depends", "lh pr create --body", "--worktree", "lh attach", "mermaid", "lh pr show", "$LH_CACHE_DIR", "lh run clean" }) |want| {
        try std.testing.expect(std.mem.find(u8, tips, want) != null);
    }
}

test "topics lists every section of the guide, in order" {
    var listed = std.mem.splitSequence(u8, topics, ", ");
    var pos: usize = 0;
    while (std.mem.findPos(u8, guide, pos, "\n## ")) |at| : (pos = at + 1) {
        const heading = guide[at + 4 ..];
        const name = heading[0 .. std.mem.findScalar(u8, heading, ':') orelse return error.TestUnexpectedResult];
        try std.testing.expectEqualStrings(name, listed.next() orelse return error.TestUnexpectedResult);
    }
    try std.testing.expect(listed.next() == null);
}
