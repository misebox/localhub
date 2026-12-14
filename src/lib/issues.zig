const std = @import("std");
const Io = std.Io;
const git = @import("git.zig");
const ids = @import("ids.zig");
const paths = @import("paths.zig");

pub const open_dir = paths.localhub_dir ++ "/issues/open";
pub const blocked_dir = paths.localhub_dir ++ "/issues/blocked";
pub const closed_dir = paths.localhub_dir ++ "/issues/closed";

/// Find an issue file in open/, blocked/ or closed/. Caller owns the returned path.
pub fn find(allocator: std.mem.Allocator, io: Io, id_text: []const u8) !?[]u8 {
    for ([_][]const u8{ open_dir, blocked_dir, closed_dir }) |dir| {
        if (try findIn(allocator, io, dir, id_text)) |path| return path;
    }
    return null;
}

/// Find an issue file in one directory. Caller owns the returned path.
pub fn findIn(allocator: std.mem.Allocator, io: Io, dir_path: []const u8, id_text: []const u8) !?[]u8 {
    var buf: ids.Buf = undefined;
    const padded = try ids.normalize(&buf, id_text);

    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer dir.close(io);

    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind == .file and ids.nameMatches(entry.name, padded)) {
            return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
        }
    }
    return null;
}

/// Branch new issues start from: base_branch in config, else main or master if it exists.
/// Returns null if none is found. The result borrows from `configured` or is a literal.
pub fn defaultBase(allocator: std.mem.Allocator, io: Io, configured: []const u8) !?[]const u8 {
    if (configured.len > 0) return configured;
    for ([_][]const u8{ "main", "master" }) |name| {
        if (try git.branchExists(allocator, io, name)) return name;
    }
    return null;
}

/// Value of "field: value" inside the leading --- frontmatter block.
pub fn frontmatterField(content: []const u8, field: []const u8) ?[]const u8 {
    const line = findFrontmatterLine(content, field) orelse return null;
    return std.mem.trim(u8, line[field.len + 1 ..], " \t\r");
}

/// Copy of `content` with "field: value" in the frontmatter set to `value`.
/// Returns null if the frontmatter has no such field. Caller owns the result.
pub fn setFrontmatterField(allocator: std.mem.Allocator, content: []const u8, field: []const u8, value: []const u8) !?[]u8 {
    const line = findFrontmatterLine(content, field) orelse return null;
    const start = @intFromPtr(line.ptr) - @intFromPtr(content.ptr);
    const end = start + line.len;
    return try std.mem.concat(allocator, u8, &.{ content[0..start], field, ": ", value, content[end..] });
}

/// Like setFrontmatterField, but adds "field: value" at the end of the
/// frontmatter when the field is missing (issues from older versions).
/// Returns null if there is no frontmatter. Caller owns the result.
pub fn putFrontmatterField(allocator: std.mem.Allocator, content: []const u8, field: []const u8, value: []const u8) !?[]u8 {
    if (try setFrontmatterField(allocator, content, field, value)) |updated| return updated;
    if (!std.mem.startsWith(u8, content, "---")) return null;
    const first_nl = std.mem.findScalar(u8, content, '\n') orelse return null;
    const close = std.mem.findPos(u8, content, first_nl, "\n---") orelse return null;
    return try std.mem.concat(allocator, u8, &.{ content[0 .. close + 1], field, ": ", value, "\n", content[close + 1 ..] });
}

test putFrontmatterField {
    const a = std.testing.allocator;
    const out = try putFrontmatterField(a, "---\nid: 001\n---\n\nbody\n", "depends", "003") orelse return error.TestUnexpectedResult;
    defer a.free(out);
    try std.testing.expectEqualStrings("---\nid: 001\ndepends: 003\n---\n\nbody\n", out);
    try std.testing.expect(try putFrontmatterField(a, "no frontmatter\n", "x", "y") == null);
}

/// Path of the issue whose frontmatter has "branch: <branch>", in open/,
/// blocked/ or closed/. Caller owns the result.
pub fn findByBranch(allocator: std.mem.Allocator, io: Io, branch: []const u8) !?[]u8 {
    for ([_][]const u8{ open_dir, blocked_dir, closed_dir }) |dir_path| {
        var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer dir.close(io);
        var iter = dir.iterate();
        while (try iter.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
            const content = try dir.readFileAlloc(io, entry.name, allocator, .limited(16 << 20));
            defer allocator.free(content);
            const recorded = frontmatterField(content, "branch") orelse continue;
            if (std.mem.eql(u8, recorded, branch)) {
                return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir_path, entry.name });
            }
        }
    }
    return null;
}

/// The whole "field: ..." line (without the newline and trailing \r) inside the frontmatter.
fn findFrontmatterLine(content: []const u8, field: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, content, '\n');
    const first = lines.next() orelse return null;
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, first, "\r"), "---")) return null;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.eql(u8, line, "---")) return null;
        if (std.mem.startsWith(u8, line, field) and
            line.len > field.len and line[field.len] == ':')
        {
            return line;
        }
    }
    return null;
}

test frontmatterField {
    const doc = "---\nid: 001\ntitle: Hello\nempty:\n---\n\ntitle: not this\n";
    try std.testing.expectEqualStrings("Hello", frontmatterField(doc, "title") orelse return error.TestUnexpectedResult);
    try std.testing.expectEqualStrings("", frontmatterField(doc, "empty") orelse return error.TestUnexpectedResult);
    try std.testing.expect(frontmatterField(doc, "missing") == null);
    try std.testing.expect(frontmatterField(doc, "titl") == null);
}

test setFrontmatterField {
    const a = std.testing.allocator;
    const doc = "---\r\nid: 001\r\nstatus: open\r\n---\r\n\r\nstatus: open\r\n";
    const out = try setFrontmatterField(a, doc, "status", "closed") orelse return error.TestUnexpectedResult;
    defer a.free(out);
    try std.testing.expectEqualStrings("---\r\nid: 001\r\nstatus: closed\r\n---\r\n\r\nstatus: open\r\n", out);
    try std.testing.expect(try setFrontmatterField(a, doc, "missing", "x") == null);
}
