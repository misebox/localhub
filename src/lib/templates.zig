//! The templates that new items start from. Each project can change them.

const std = @import("std");
const paths = @import("paths.zig");
const text_file = @import("text_file.zig");

pub const Kind = enum { proposal };

pub const dir = paths.localhub_dir ++ "/templates";
pub const max_size = 64 << 10;

/// The text of a project without its own.
pub fn defaultOf(kind: Kind) []const u8 {
    return switch (kind) {
        .proposal => @embedFile("../resources/proposal-template.md"),
    };
}

/// The file of the template, with the default text when it is missing.
pub fn fileOf(kind: Kind) text_file.TextFile {
    return switch (kind) {
        inline else => |known| .{
            .path = dir ++ "/" ++ @tagName(known) ++ ".md",
            .lock_path = paths.localhub_dir ++ "/tmp/template-" ++ @tagName(known) ++ ".lock",
            .missing = defaultOf(known),
        },
    };
}

test "the default proposal template has a section for each part" {
    const text = defaultOf(.proposal);
    for ([_][]const u8{ "## What\n", "## Why\n", "## Tests\n" }) |heading| {
        try std.testing.expect(std.mem.indexOf(u8, text, heading) != null);
    }
    try std.testing.expectEqualStrings(".localhub/templates/proposal.md", fileOf(.proposal).path);
}
