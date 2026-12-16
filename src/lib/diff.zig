//! Parse the unified diff `git diff` writes into files, hunks and numbered lines.

const std = @import("std");

pub const LineKind = enum { context, add, del, note };

pub const Line = struct {
    kind: LineKind,
    /// Line number in the old file; 0 for added lines and notes.
    old: u32,
    /// Line number in the new file; 0 for deleted lines and notes.
    new: u32,
    /// The line without its leading " ", "+" or "-".
    text: []const u8,
};

pub const Hunk = struct {
    /// "@@ -10,6 +10,8 @@ fn main()"
    header: []const u8,
    lines: []const Line,
};

pub const Status = enum { modified, added, deleted, renamed };

pub const File = struct {
    /// Path in the new version; the old path for a deleted file.
    path: []const u8,
    /// Path before a rename, or null.
    old_path: ?[]const u8 = null,
    status: Status = .modified,
    binary: bool = false,
    /// Hash of the new content, as long as the diff has it. Null if only the name
    /// or the mode changed.
    blob: ?[]const u8 = null,
    hunks: []const Hunk = &.{},

    /// Index of the line with new line number `n` (context or added), or null.
    pub fn findNewLine(self: File, n: u32) ?struct { hunk: usize, line: usize } {
        for (self.hunks, 0..) |h, hi| {
            for (h.lines, 0..) |l, li| {
                if (l.new == n and l.kind != .del and l.kind != .note) return .{ .hunk = hi, .line = li };
            }
        }
        return null;
    }
};

/// Parse `text`. Slices point into `text`; the arrays are allocated with
/// `arena`, which the caller frees as a whole.
pub fn parse(arena: std.mem.Allocator, text: []const u8) ![]File {
    var file_list: std.ArrayList(File) = .empty;
    var hunks: std.ArrayList(Hunk) = .empty;
    var lines: std.ArrayList(Line) = .empty;
    var current: ?File = null;
    var hunk_header: ?[]const u8 = null;
    var old_no: u32 = 0;
    var new_no: u32 = 0;
    var old_left: u32 = 0;
    var new_left: u32 = 0;
    var skip_binary = false;

    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const in_hunk = hunk_header != null and (old_left > 0 or new_left > 0);

        // An empty line inside a hunk is an empty context line whose " " was stripped.
        if (in_hunk and (line.len == 0 or line[0] == ' ' or line[0] == '+' or line[0] == '-')) {
            switch (if (line.len == 0) ' ' else line[0]) {
                ' ' => {
                    try lines.append(arena, .{ .kind = .context, .old = old_no, .new = new_no, .text = if (line.len == 0) line else line[1..] });
                    old_no += 1;
                    new_no += 1;
                    old_left -|= 1;
                    new_left -|= 1;
                },
                '+' => {
                    try lines.append(arena, .{ .kind = .add, .old = 0, .new = new_no, .text = line[1..] });
                    new_no += 1;
                    new_left -|= 1;
                },
                else => {
                    try lines.append(arena, .{ .kind = .del, .old = old_no, .new = 0, .text = line[1..] });
                    old_no += 1;
                    old_left -|= 1;
                },
            }
            continue;
        }
        if (hunk_header != null and std.mem.startsWith(u8, line, "\\")) {
            try lines.append(arena, .{ .kind = .note, .old = 0, .new = 0, .text = line });
            continue;
        }

        if (std.mem.startsWith(u8, line, "diff --git ")) {
            try endHunk(arena, &hunks, &lines, &hunk_header);
            if (current) |*f| try endFile(arena, &file_list, f, &hunks);
            current = .{ .path = pathFromDiffLine(line["diff --git ".len..]) };
            skip_binary = false;
            continue;
        }
        const f = if (current) |*c| c else continue;
        if (skip_binary) continue;

        if (std.mem.startsWith(u8, line, "@@ ")) {
            try endHunk(arena, &hunks, &lines, &hunk_header);
            const r = parseHunkHeader(line) orelse continue;
            hunk_header = line;
            old_no = r.old_start;
            new_no = r.new_start;
            old_left = r.old_count;
            new_left = r.new_count;
        } else if (hunk_header != null) {
            // Text after a finished hunk that is not a new hunk: ignore it.
        } else if (std.mem.startsWith(u8, line, "+++ ")) {
            const p = line[4..];
            if (!std.mem.eql(u8, p, "/dev/null")) f.path = stripPrefix(p, "b/");
        } else if (std.mem.startsWith(u8, line, "--- ")) {
            const p = line[4..];
            if (!std.mem.eql(u8, p, "/dev/null")) f.path = stripPrefix(p, "a/");
        } else if (std.mem.startsWith(u8, line, "index ")) {
            f.blob = newBlob(line["index ".len..]);
        } else if (std.mem.startsWith(u8, line, "new file mode")) {
            f.status = .added;
        } else if (std.mem.startsWith(u8, line, "deleted file mode")) {
            f.status = .deleted;
        } else if (std.mem.startsWith(u8, line, "rename from ")) {
            f.status = .renamed;
            f.old_path = line["rename from ".len..];
        } else if (std.mem.startsWith(u8, line, "rename to ")) {
            f.path = line["rename to ".len..];
        } else if (std.mem.startsWith(u8, line, "Binary files ") or std.mem.eql(u8, line, "GIT binary patch")) {
            f.binary = true;
            skip_binary = true;
        }
    }
    try endHunk(arena, &hunks, &lines, &hunk_header);
    if (current) |*f| try endFile(arena, &file_list, f, &hunks);
    return file_list.toOwnedSlice(arena);
}

fn endHunk(arena: std.mem.Allocator, hunks: *std.ArrayList(Hunk), lines: *std.ArrayList(Line), header: *?[]const u8) !void {
    const h = header.* orelse return;
    try hunks.append(arena, .{ .header = h, .lines = try lines.toOwnedSlice(arena) });
    header.* = null;
}

fn endFile(arena: std.mem.Allocator, file_list: *std.ArrayList(File), f: *File, hunks: *std.ArrayList(Hunk)) !void {
    f.hunks = try hunks.toOwnedSlice(arena);
    try file_list.append(arena, f.*);
}

/// "111..222 100644" -> "222".
fn newBlob(hashes: []const u8) ?[]const u8 {
    const dots = std.mem.find(u8, hashes, "..") orelse return null;
    const new = hashes[dots + 2 ..];
    return new[0 .. std.mem.findScalar(u8, new, ' ') orelse new.len];
}

/// "a/src/x.zig b/src/x.zig" -> "src/x.zig". The "+++"/"---" lines override it
/// when present; this covers mode-only changes and binary files.
fn pathFromDiffLine(rest: []const u8) []const u8 {
    if (std.mem.find(u8, rest, " b/")) |i| return rest[i + 3 ..];
    return stripPrefix(rest, "a/");
}

fn stripPrefix(p: []const u8, prefix: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, p, prefix)) p[prefix.len..] else p;
}

pub const HunkRange = struct { old_start: u32, old_count: u32, new_start: u32, new_count: u32 };

/// "@@ -10,6 +12 @@ ..." -> 10, 6, 12, 1.
pub fn parseHunkHeader(line: []const u8) ?HunkRange {
    const end = std.mem.findPos(u8, line, 3, " @@") orelse return null;
    var parts = std.mem.splitScalar(u8, line[3..end], ' ');
    const old = parts.next() orelse return null;
    const new = parts.next() orelse return null;
    if (old.len < 2 or old[0] != '-' or new.len < 2 or new[0] != '+') return null;
    const o = parseRange(old[1..]) orelse return null;
    const n = parseRange(new[1..]) orelse return null;
    return .{ .old_start = o[0], .old_count = o[1], .new_start = n[0], .new_count = n[1] };
}

fn parseRange(s: []const u8) ?[2]u32 {
    if (std.mem.findScalar(u8, s, ',')) |c| {
        const start = std.fmt.parseInt(u32, s[0..c], 10) catch return null;
        const count = std.fmt.parseInt(u32, s[c + 1 ..], 10) catch return null;
        return .{ start, count };
    }
    return .{ std.fmt.parseInt(u32, s, 10) catch return null, 1 };
}

test parse {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\diff --git a/src/a.zig b/src/a.zig
        \\index 111..222 100644
        \\--- a/src/a.zig
        \\+++ b/src/a.zig
        \\@@ -1,3 +1,4 @@ fn x()
        \\ one
        \\-two
        \\+TWO
        \\+2.5
        \\ three
        \\\ No newline at end of file
        \\diff --git a/new.txt b/new.txt
        \\new file mode 100644
        \\--- /dev/null
        \\+++ b/new.txt
        \\@@ -0,0 +1 @@
        \\+--- looks like a header
        \\diff --git a/img.png b/img.png
        \\new file mode 100644
        \\GIT binary patch
        \\literal 3
        \\Kcmb=f
        \\diff --git a/gone.txt b/gone.txt
        \\deleted file mode 100644
        \\--- a/gone.txt
        \\+++ /dev/null
        \\@@ -1 +0,0 @@
        \\-bye
        \\
    ;
    const files = try parse(arena, text);
    try std.testing.expectEqual(@as(usize, 4), files.len);

    const a = files[0];
    try std.testing.expectEqualStrings("src/a.zig", a.path);
    try std.testing.expectEqualStrings("222", a.blob orelse "");
    try std.testing.expectEqual(@as(usize, 1), a.hunks.len);
    const l = a.hunks[0].lines;
    try std.testing.expectEqual(@as(usize, 6), l.len);
    try std.testing.expectEqual(LineKind.del, l[1].kind);
    try std.testing.expectEqual(@as(u32, 2), l[1].old);
    try std.testing.expectEqual(@as(u32, 3), l[3].new);
    try std.testing.expectEqualStrings("2.5", l[3].text);
    try std.testing.expectEqual(LineKind.note, l[5].kind);
    const pos = a.findNewLine(4) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 4), pos.line);
    try std.testing.expect(a.findNewLine(9) == null);

    try std.testing.expectEqual(Status.added, files[1].status);
    try std.testing.expectEqualStrings("--- looks like a header", files[1].hunks[0].lines[0].text);
    try std.testing.expect(files[2].binary);
    try std.testing.expectEqualStrings("img.png", files[2].path);
    try std.testing.expectEqual(Status.deleted, files[3].status);
    try std.testing.expectEqualStrings("gone.txt", files[3].path);
}
