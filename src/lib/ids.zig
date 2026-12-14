const std = @import("std");

/// Large enough for any u32.
pub const Buf = [10]u8;

/// Zero-pad to at least 3 digits: 7 -> "007", 1234 -> "1234".
pub fn format(buf: *Buf, id: u32) []const u8 {
    return std.fmt.bufPrint(buf, "{d:0>3}", .{id}) catch unreachable; // u32 has at most 10 digits
}

/// Parse a user-given id ("7", "007") and return its padded form.
pub fn normalize(buf: *Buf, text: []const u8) error{InvalidId}![]const u8 {
    const id = std.fmt.parseInt(u32, text, 10) catch return error.InvalidId;
    return format(buf, id);
}

/// Whether a file or directory name belongs to the padded id: "007-title.md" for "007".
pub fn nameMatches(name: []const u8, padded_id: []const u8) bool {
    return std.mem.startsWith(u8, name, padded_id) and
        name.len > padded_id.len and
        name[padded_id.len] == '-';
}

test format {
    var buf: Buf = undefined;
    try std.testing.expectEqualStrings("007", format(&buf, 7));
    try std.testing.expectEqualStrings("1234", format(&buf, 1234));
    try std.testing.expectEqualStrings("4294967295", format(&buf, std.math.maxInt(u32)));
}

test nameMatches {
    try std.testing.expect(nameMatches("100-x.md", "100"));
    try std.testing.expect(!nameMatches("1000-x.md", "100"));
}
