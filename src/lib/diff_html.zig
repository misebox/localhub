//! Draw a parsed diff as HTML, in the pages of a review and of a commit.

const std = @import("std");
const Io = std.Io;
const diff = @import("diff.zig");
const html = @import("html.zig");

/// A file with more lines than this starts folded.
const open_limit = 500;

/// Whether the file starts open.
pub fn startsOpen(file: diff.File) bool {
    var lines: usize = 0;
    for (file.hunks) |h| lines += h.lines.len;
    return lines <= open_limit;
}

/// Every file of `files` with its lines; file n has the id "fn".
pub fn writeFiles(w: *Io.Writer, files: []const diff.File) !void {
    for (files, 0..) |file, fi| {
        try writeFileStart(w, file, fi, startsOpen(file), 0);
        if (try writeNoLines(w, file)) {
            try w.writeAll("</details>\n");
            continue;
        }
        try w.writeAll("<table class=\"diff\">\n");
        for (file.hunks) |h| {
            try writeHunkHeader(w, h);
            for (h.lines) |l| try writeLine(w, l, null);
        }
        try w.writeAll("</table>\n</details>\n");
    }
}

/// The opening of a file's block: its name and how it changed.
/// `count`: findings on it, shown unless 0.
pub fn writeFileStart(w: *Io.Writer, file: diff.File, index: usize, open: bool, count: usize) !void {
    try w.print("<details id=\"f{d}\" class=\"file\"{s}><summary>", .{ index, if (open) " open" else "" });
    try html.escaped(w, file.path);
    if (file.old_path) |old| {
        try w.writeAll(" <span class=\"muted\">(renamed from ");
        try html.escaped(w, old);
        try w.writeAll(")</span>");
    }
    switch (file.status) {
        .added => try w.writeAll(" <span class=\"tag add\">new</span>"),
        .deleted => try w.writeAll(" <span class=\"tag del\">deleted</span>"),
        else => {},
    }
    if (count > 0) try w.print(" <span class=\"count\">{d}</span>", .{count});
    try w.writeAll("</summary>\n");
}

/// Say why a file has no lines to show. False if it has some.
pub fn writeNoLines(w: *Io.Writer, file: diff.File) !bool {
    if (file.binary) {
        try w.writeAll("<p class=\"muted\">Binary file</p>\n");
    } else if (file.hunks.len == 0) {
        try w.writeAll("<p class=\"muted\">No text changes</p>\n");
    } else return false;
    return true;
}

pub fn writeHunkHeader(w: *Io.Writer, h: diff.Hunk) !void {
    try w.writeAll("<tr class=\"hunk\"><td></td><td></td><td>");
    try html.escaped(w, h.header);
    try w.writeAll("</td></tr>\n");
}

/// `path`: the file's path when its new lines take comments.
pub fn writeLine(w: *Io.Writer, l: diff.Line, path: ?[]const u8) !void {
    const class, const sign = switch (l.kind) {
        .context => .{ "ctx", " " },
        .add => .{ "add", "+" },
        .del => .{ "del", "-" },
        .note => .{ "nonl", "" },
    };
    try w.print("<tr class=\"{s}\"><td class=\"n\">", .{class});
    if (path) |p| if (l.new > 0) {
        try w.writeAll("<button type=\"button\" class=\"addc\" data-at=\"");
        try html.escaped(w, p);
        try w.print(":{d}\" aria-label=\"Comment on line {d}\">+</button>", .{ l.new, l.new });
    };
    if (l.old > 0) try w.print("{d}", .{l.old});
    try w.writeAll("</td><td class=\"n\">");
    if (l.new > 0) try w.print("{d}", .{l.new});
    try w.print("</td><td class=\"code\">{s}", .{sign});
    try html.escaped(w, l.text);
    try w.writeAll("</td></tr>\n");
}

test writeFiles {
    var aw: Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeFiles(&aw.writer, &.{
        .{ .path = "a.txt", .status = .added, .hunks = &.{.{ .header = "@@ -0,0 +1 @@", .lines = &.{.{ .kind = .add, .old = 0, .new = 1, .text = "<b>" }} }} },
        .{ .path = "b.png", .binary = true },
    });
    try std.testing.expectEqualStrings(
        \\<details id="f0" class="file" open><summary>a.txt <span class="tag add">new</span></summary>
        \\<table class="diff">
        \\<tr class="hunk"><td></td><td></td><td>@@ -0,0 +1 @@</td></tr>
        \\<tr class="add"><td class="n"></td><td class="n">1</td><td class="code">+&lt;b&gt;</td></tr>
        \\</table>
        \\</details>
        \\<details id="f1" class="file" open><summary>b.png</summary>
        \\<p class="muted">Binary file</p>
        \\</details>
        \\
    , aw.written());
}
