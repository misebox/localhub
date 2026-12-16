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

/// "#003, #005" for the dependencies of an issue that are not closed, or "".
/// Caller owns the result.
pub fn waitingFor(allocator: std.mem.Allocator, io: Io, content: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var it = std.mem.splitScalar(u8, frontmatterField(content, "depends") orelse "", ',');
    while (it.next()) |raw| {
        const id = std.mem.trim(u8, raw, " \t");
        if (id.len == 0) continue;
        const closed = findIn(allocator, io, closed_dir, id) catch null;
        if (closed) |p| {
            allocator.free(p);
            continue;
        }
        if (out.items.len > 0) try out.appendSlice(allocator, ", ");
        try out.print(allocator, "#{s}", .{id});
    }
    return out.toOwnedSlice(allocator);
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

/// Path of the issue `branch` belongs to: "feature/issue-001-..." names it,
/// and a branch attached with `lh issue link` is found by its "branch:"
/// field. Caller owns the result.
pub fn findForBranch(allocator: std.mem.Allocator, io: Io, branch: []const u8) !?[]u8 {
    if (parseIssueBranch(branch)) |id| {
        if (try find(allocator, io, id)) |p| return p;
    }
    return findByBranch(allocator, io, branch);
}

/// "feature/issue-001-slug" -> "001"
fn parseIssueBranch(branch: []const u8) ?[]const u8 {
    const prefix = "feature/issue-";
    if (!std.mem.startsWith(u8, branch, prefix)) return null;
    const rest = branch[prefix.len..];
    const id_part = rest[0 .. std.mem.findScalar(u8, rest, '-') orelse return null];
    _ = std.fmt.parseInt(u32, id_part, 10) catch return null;
    return id_part;
}

test parseIssueBranch {
    try std.testing.expectEqualStrings("001", parseIssueBranch("feature/issue-001-add-login") orelse "");
    try std.testing.expect(parseIssueBranch("feature/other") == null);
    try std.testing.expect(parseIssueBranch("feature/issue-x-y") == null);
}

/// The "### auto" sections `lh flush` appends (lists of edited files), taken
/// out of an issue: the text without them, and each listed path once.
pub const AutoSplit = struct {
    text: []const u8,
    files: []const []const u8,
    /// Number of "### auto" sections. lh before 0.2 wrote them without file names.
    sections: usize,
};

pub fn splitAuto(arena: std.mem.Allocator, content: []const u8) !AutoSplit {
    var text: std.ArrayList(u8) = .empty;
    var seen: std.StringArrayHashMapUnmanaged(void) = .empty;
    var in_auto = false;
    var sections: usize = 0;
    var it = std.mem.splitScalar(u8, content, '\n');
    var first = true;
    while (it.next()) |line| {
        const t = std.mem.trimEnd(u8, line, "\r");
        if (std.mem.startsWith(u8, t, "#")) {
            in_auto = std.mem.eql(u8, t, "### auto");
            if (in_auto) sections += 1;
        }
        if (in_auto) {
            if (std.mem.startsWith(u8, t, "- ")) try seen.put(arena, t[2..], {});
            continue;
        }
        if (!first) try text.append(arena, '\n');
        try text.appendSlice(arena, line);
        first = false;
    }
    // Drop the blank lines the removed sections leave at the end.
    const trimmed = std.mem.trimEnd(u8, text.items, "\n");
    return .{
        .text = if (trimmed.len < text.items.len) text.items[0 .. trimmed.len + 1] else text.items,
        .files = seen.keys(),
        .sections = sections,
    };
}

test splitAuto {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const s = try splitAuto(arena_state.allocator(), "# T\n\n## Description\n\nx\n\n### auto\n\nEdited 2 files:\n- a.zig\n- b.zig\n\n### 2026-12-15\n\nnote\n\n### auto\n\nEdited 1 file:\n- a.zig\n");
    try std.testing.expectEqualStrings("# T\n\n## Description\n\nx\n\n### 2026-12-15\n\nnote\n", s.text);
    try std.testing.expectEqual(@as(usize, 2), s.files.len);
    try std.testing.expectEqualStrings("b.zig", s.files[1]);
    try std.testing.expectEqual(@as(usize, 2), s.sections);

    const old = try splitAuto(arena_state.allocator(), "# T\n\n### auto\n\n3 files edited\n");
    try std.testing.expectEqualStrings("# T\n", old.text);
    try std.testing.expectEqual(@as(usize, 0), old.files.len);
    try std.testing.expectEqual(@as(usize, 1), old.sections);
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
