//! Show a review for people: each finding next to the diff lines it is about,
//! in the terminal or as an HTML page.

const std = @import("std");
const Io = std.Io;
const diff = @import("../lib/diff.zig");
const html = @import("../lib/html.zig");
const issues = @import("../lib/issues.zig");
const refs = @import("../lib/refs.zig");

pub const Finding = struct {
    perspective: []const u8,
    /// Repository-relative path, or null for a finding about the whole change.
    path: ?[]const u8 = null,
    /// Line in the new version of the file; 0 for the whole file.
    line: u32 = 0,
    text: []const u8,
    /// The review it is in, such as "001".
    review: []const u8 = "",
    /// Its place in its perspective's file, from 1. Files are only added to,
    /// so "<perspective>.<n>" names it for good.
    n: u32 = 0,
    resolved: ?Resolution = null,
    replies: []const Reply = &.{},

    /// "security.2".
    pub fn id(self: Finding, arena: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s}.{d}", .{ self.perspective, self.n });
    }
};

/// A line of a review's `resolved` file: "<finding>\t<date>\t<review>",
/// where <review> is the review it was resolved in, or empty.
pub const Resolution = struct {
    date: []const u8,
    in: ?[]const u8,
};

pub const resolved_file = "resolved";

/// The resolution of finding `id` in a `resolved` file's text, if any.
pub fn findResolution(text: []const u8, id: []const u8) ?Resolution {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        if (!std.mem.eql(u8, fields.next() orelse continue, id)) continue;
        const date = fields.next() orelse "";
        const in = fields.next() orelse "";
        return .{ .date = date, .in = if (in.len > 0) in else null };
    }
    return null;
}

test findResolution {
    const text = "security.1\t2026-12-15\t002\nstyle.2\t2026-12-16\t\n";
    const r = findResolution(text, "security.1") orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("002", r.in orelse "");
    const s = findResolution(text, "style.2") orelse return error.TestUnexpectedResult;
    try std.testing.expect(s.in == null);
    try std.testing.expect(findResolution(text, "security.2") == null);
    try std.testing.expect(findResolution(text, "security") == null);
}

/// A reply to a finding. A review's `replies` file has them in the order
/// written, each "### <finding> <date> <time>", a blank line and the text.
pub const Reply = struct {
    finding: []const u8,
    at: []const u8,
    text: []const u8,
};

pub const replies_file = "replies";

pub fn parseReplies(arena: std.mem.Allocator, content: []const u8) ![]const Reply {
    var out: std.ArrayList(Reply) = .empty;
    var sections = std.mem.splitSequence(u8, content, "\n### ");
    while (sections.next()) |raw| {
        const s = if (std.mem.startsWith(u8, raw, "### ")) raw[4..] else raw;
        const end = std.mem.findScalar(u8, s, '\n') orelse s.len;
        var head = std.mem.tokenizeScalar(u8, s[0..end], ' ');
        const finding = head.next() orelse continue;
        try out.append(arena, .{ .finding = finding, .at = std.mem.trim(u8, head.rest(), " \r"), .text = std.mem.trim(u8, s[end..], " \t\r\n") });
    }
    return out.items;
}

test parseReplies {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const r = try parseReplies(arena_state.allocator(), "### security.1 2026-12-15 10:00:00\n\nWon't fix:\nit is internal.\n\n### style.2 2026-12-15 10:01:00\n\nDone\n");
    try std.testing.expectEqual(@as(usize, 2), r.len);
    try std.testing.expectEqualStrings("security.1", r[0].finding);
    try std.testing.expectEqualStrings("2026-12-15 10:00:00", r[0].at);
    try std.testing.expectEqualStrings("Won't fix:\nit is internal.", r[0].text);
    try std.testing.expectEqualStrings("Done", r[1].text);
}

/// Unresolved findings of the reviews before `r` that share an issue with
/// it, oldest first. `all`: every review, in id order.
pub fn earlierOpen(arena: std.mem.Allocator, all: []const Review, r: Review) ![]const Finding {
    const n = std.fmt.parseInt(u32, r.id, 10) catch 0;
    var out: std.ArrayList(Finding) = .empty;
    for (all) |o| {
        if ((std.fmt.parseInt(u32, o.id, 10) catch 0) >= n) continue;
        const shared = for (o.issues) |i| {
            if (r.has(i)) break true;
        } else false;
        if (!shared) continue;
        for (o.findings) |f| {
            if (f.resolved == null) try out.append(arena, f);
        }
    }
    return out.items;
}

/// Findings of `r` that are not resolved.
pub fn openCount(r: Review) usize {
    var n: usize = 0;
    for (r.findings) |f| {
        if (f.resolved == null) n += 1;
    }
    return n;
}

/// Every review, active and done, in id order.
pub fn loadAll(arena: std.mem.Allocator, io: Io) ![]Review {
    var list: std.ArrayList(Review) = .empty;
    for ([_][]const u8{ "active", "done" }) |state| {
        const parent = try std.fmt.allocPrint(arena, ".localhub/reviews/{s}", .{state});
        var dir = Io.Dir.cwd().openDir(io, parent, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer dir.close(io);
        var iter = dir.iterate();
        while (try iter.next(io)) |entry| {
            if (entry.kind != .directory) continue;
            const id = try arena.dupe(u8, entry.name);
            const review_dir = try std.fmt.allocPrint(arena, "{s}/{s}", .{ parent, id });
            try list.append(arena, try load(arena, io, review_dir, id, std.mem.eql(u8, state, "done")));
        }
    }
    std.mem.sort(Review, list.items, {}, struct {
        fn lt(_: void, a: Review, b: Review) bool {
            return (std.fmt.parseInt(u32, a.id, 10) catch 0) < (std.fmt.parseInt(u32, b.id, 10) catch 0);
        }
    }.lt);
    return list.items;
}

/// Where a finding is shown.
pub const Place = union(enum) {
    general,
    /// Its file is not in the diff.
    outside,
    /// The whole file, or a line outside the diff's hunks: shown above the file's diff.
    file: usize,
    line: struct { file: usize, hunk: usize, line: usize },
};

/// In a review directory: "---\nissue: 001 004\nbranch: ...\nhead: <commit>\nbase: main\ncreated: ...\n---\n",
/// written by `lh review start`; `lh review merge` adds "merged: <commit>".
/// Older reviews have none.
pub const info_file = "info";

pub const Review = struct {
    id: []const u8,
    done: bool,
    verdict: ?[]const u8,
    /// The issues it belongs to, such as "001".
    issues: []const []const u8,
    /// The merge commit, once `lh review merge` merged it.
    merged: ?[]const u8,
    /// The branch it reviewed; null in reviews older than lh 0.3.
    branch: ?[]const u8,
    /// The commit the branch was at; null in reviews older than lh 0.3.
    head: ?[]const u8,
    /// The branch it is compared with and merged into.
    base: ?[]const u8,
    created: ?[]const u8,
    /// When a file of it last changed, in seconds since the epoch.
    updated: i64,
    files: []const diff.File,
    findings: []const Finding,
    places: []const Place,

    pub fn has(self: Review, issue: []const u8) bool {
        for (self.issues) |i| {
            if (std.mem.eql(u8, i, issue)) return true;
        }
        return false;
    }
};

/// "### src/x.zig:42", "### src/x.zig" or "### (general)": the line that starts
/// each finding in a perspective file. Caller owns the result.
pub fn findingHeading(allocator: std.mem.Allocator, path: ?[]const u8, line: u32) ![]u8 {
    const p = path orelse return allocator.dupe(u8, "### (general)");
    if (line == 0) return std.fmt.allocPrint(allocator, "### {s}", .{p});
    return std.fmt.allocPrint(allocator, "### {s}:{d}", .{ p, line });
}

/// "src/x.zig:42" -> path and line; "src/x.zig" -> line 0. Null if the line
/// number is not a positive number.
pub fn parseLocation(text: []const u8) ?struct { path: []const u8, line: u32 } {
    if (std.mem.findScalarLast(u8, text, ':')) |c| {
        const n = std.fmt.parseInt(u32, text[c + 1 ..], 10) catch return null;
        if (n == 0 or c == 0) return null;
        return .{ .path = text[0..c], .line = n };
    }
    return .{ .path = text, .line = 0 };
}

/// The findings in one perspective file. Each starts with a heading line
/// (see findingHeading). Text before the first heading was written by an
/// older lh: one general finding per paragraph.
pub fn parseFindings(arena: std.mem.Allocator, perspective: []const u8, content: []const u8) ![]Finding {
    var out: std.ArrayList(Finding) = .empty;
    const marker = "\n## Findings\n";
    const body = if (std.mem.find(u8, content, marker)) |i| content[i + marker.len ..] else return out.toOwnedSlice(arena);

    const first_heading = if (std.mem.startsWith(u8, body, "### "))
        0
    else if (std.mem.find(u8, body, "\n### ")) |i| i + 1 else body.len;
    var paras = std.mem.splitSequence(u8, body[0..first_heading], "\n\n");
    while (paras.next()) |p| {
        const t = std.mem.trim(u8, p, " \t\r\n");
        if (t.len > 0) try out.append(arena, .{ .perspective = perspective, .text = t });
    }

    var current: ?Finding = null;
    var text_start: usize = 0;
    var pos: usize = first_heading;
    while (pos < body.len) {
        const end = std.mem.findScalarPos(u8, body, pos, '\n') orelse body.len;
        const line = body[pos..end];
        if (std.mem.startsWith(u8, line, "### ")) {
            if (current) |*f| {
                f.text = std.mem.trim(u8, body[text_start..pos], " \t\r\n");
                try out.append(arena, f.*);
            }
            const heading = std.mem.trim(u8, line[4..], " \t\r");
            current = .{ .perspective = perspective, .text = "" };
            if (!std.mem.eql(u8, heading, "(general)")) {
                if (parseLocation(heading)) |loc| {
                    current.?.path = loc.path;
                    current.?.line = loc.line;
                }
            }
            text_start = end;
        }
        pos = end + 1;
    }
    if (current) |*f| {
        f.text = std.mem.trim(u8, body[text_start..], " \t\r\n");
        try out.append(arena, f.*);
    }
    return out.toOwnedSlice(arena);
}

test parseFindings {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const doc = "---\nperspective: security\n---\n\n# security Review\n\n## Findings\n\n### src/a.zig:12\n\nUnchecked input\nsecond line\n\n### (general)\n\nNo tests\n\n### README.md\n\nTypo\n\n";
    const f = try parseFindings(arena, "security", doc);
    try std.testing.expectEqual(@as(usize, 3), f.len);
    try std.testing.expectEqualStrings("src/a.zig", f[0].path orelse "");
    try std.testing.expectEqual(@as(u32, 12), f[0].line);
    try std.testing.expectEqualStrings("Unchecked input\nsecond line", f[0].text);
    try std.testing.expect(f[1].path == null);
    try std.testing.expectEqual(@as(u32, 0), f[2].line);

    const old = try parseFindings(arena, "style", "# style Review\n\n## Findings\n\nOne\n\nTwo\n\n### a.txt:3\n\nThree\n\n");
    try std.testing.expectEqual(@as(usize, 3), old.len);
    try std.testing.expectEqualStrings("Two", old[1].text);
    try std.testing.expect(old[0].path == null);
    try std.testing.expectEqualStrings("Three", old[2].text);
    try std.testing.expectEqual(@as(u32, 3), old[2].line);
}

/// Read a review directory: its diff, findings and verdict.
pub fn load(arena: std.mem.Allocator, io: Io, review_dir: []const u8, id: []const u8, done: bool) !Review {
    var dir = try Io.Dir.cwd().openDir(io, review_dir, .{ .iterate = true });
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var updated: i64 = 0;
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (dir.statFile(io, entry.name, .{})) |st| updated = @max(updated, st.mtime.toSeconds()) else |_| {}
        if (!std.mem.endsWith(u8, entry.name, ".md")) continue;
        try names.append(arena, try arena.dupe(u8, entry.name));
    }
    std.mem.sort([]const u8, names.items, {}, lessThanString);

    var verdict: ?[]const u8 = null;
    var findings: std.ArrayList(Finding) = .empty;
    for (names.items) |name| {
        const content = try dir.readFileAlloc(io, name, arena, .limited(16 << 20));
        if (std.mem.eql(u8, name, "summary.md")) {
            verdict = issues.frontmatterField(content, "verdict");
            continue;
        }
        const perspective = issues.frontmatterField(content, "perspective") orelse name[0 .. name.len - 3];
        try findings.appendSlice(arena, try parseFindings(arena, perspective, content));
    }
    const resolved = dir.readFileAlloc(io, resolved_file, arena, .limited(1 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    const replies_text = dir.readFileAlloc(io, replies_file, arena, .limited(16 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    const replies = try parseReplies(arena, replies_text);
    for (findings.items, 0..) |*f, i| {
        f.review = id;
        f.n = if (i > 0 and std.mem.eql(u8, findings.items[i - 1].perspective, f.perspective)) findings.items[i - 1].n + 1 else 1;
        const fid = try f.id(arena);
        f.resolved = findResolution(resolved, fid);
        var mine: std.ArrayList(Reply) = .empty;
        for (replies) |r| {
            if (std.mem.eql(u8, r.finding, fid)) try mine.append(arena, r);
        }
        f.replies = mine.items;
    }

    const patch = dir.readFileAlloc(io, "diff.patch", arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    const files = try diff.parse(arena, patch);

    const places = try arena.alloc(Place, findings.items.len);
    for (findings.items, places) |f, *p| p.* = place(files, f);

    const info = try readInfo(arena, io, dir);
    return .{ .id = id, .done = done, .verdict = verdict, .issues = info.issues, .merged = info.merged, .branch = info.branch, .head = info.head, .base = info.base, .created = info.created, .updated = updated, .files = files, .findings = findings.items, .places = places };
}

pub const Info = struct {
    issues: []const []const u8 = &.{},
    branch: ?[]const u8 = null,
    /// The commit the branch was at when the review started.
    head: ?[]const u8 = null,
    base: ?[]const u8 = null,
    created: ?[]const u8 = null,
    merged: ?[]const u8 = null,

    pub fn has(self: Info, issue: []const u8) bool {
        for (self.issues) |i| {
            if (std.mem.eql(u8, i, issue)) return true;
        }
        return false;
    }
};

/// The review's info file; all null if it has none.
pub fn readInfo(arena: std.mem.Allocator, io: Io, dir: Io.Dir) !Info {
    const info = dir.readFileAlloc(io, info_file, arena, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    return parseInfo(arena, info);
}

pub fn parseInfo(arena: std.mem.Allocator, info: []const u8) !Info {
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, issues.frontmatterField(info, "issue") orelse "", ' ');
    while (it.next()) |i| try list.append(arena, i);
    return .{
        .issues = list.items,
        .branch = nonEmpty(info, "branch"),
        .head = nonEmpty(info, "head"),
        .base = nonEmpty(info, "base"),
        .created = nonEmpty(info, "created"),
        .merged = nonEmpty(info, "merged"),
    };
}

fn nonEmpty(info: []const u8, field: []const u8) ?[]const u8 {
    const v = issues.frontmatterField(info, field) orelse return null;
    return if (v.len > 0) v else null;
}

/// A review of an issue, without its diff and findings.
pub const Brief = struct {
    id: []const u8,
    done: bool,
    verdict: ?[]const u8,
    created: ?[]const u8,
    merged: bool,
};

/// The reviews of issue `issue_id` ("001"), oldest first.
pub fn reviewsOf(arena: std.mem.Allocator, io: Io, issue_id: []const u8) ![]Brief {
    var list: std.ArrayList(Brief) = .empty;
    for ([_][]const u8{ "active", "done" }) |state| {
        const parent = try std.fmt.allocPrint(arena, ".localhub/reviews/{s}", .{state});
        var pdir = Io.Dir.cwd().openDir(io, parent, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer pdir.close(io);
        var iter = pdir.iterate();
        while (try iter.next(io)) |entry| {
            if (entry.kind != .directory) continue;
            var dir = pdir.openDir(io, entry.name, .{}) catch continue;
            defer dir.close(io);
            const info = try readInfo(arena, io, dir);
            if (!info.has(issue_id)) continue;
            const summary = dir.readFileAlloc(io, "summary.md", arena, .limited(1 << 16)) catch null;
            try list.append(arena, .{
                .id = try arena.dupe(u8, entry.name),
                .done = std.mem.eql(u8, state, "done"),
                .verdict = if (summary) |s| issues.frontmatterField(s, "verdict") else null,
                .created = info.created,
                .merged = info.merged != null,
            });
        }
    }
    std.mem.sort(Brief, list.items, {}, struct {
        fn lt(_: void, a: Brief, b: Brief) bool {
            return (std.fmt.parseInt(u32, a.id, 10) catch 0) < (std.fmt.parseInt(u32, b.id, 10) catch 0);
        }
    }.lt);
    return list.items;
}

fn lessThanString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn place(files: []const diff.File, f: Finding) Place {
    const path = f.path orelse return .general;
    const fi = fileIndex(files, path) orelse return .outside;
    if (f.line == 0) return .{ .file = fi };
    const pos = files[fi].findNewLine(f.line) orelse return .{ .file = fi };
    return .{ .line = .{ .file = fi, .hunk = pos.hunk, .line = pos.line } };
}

pub fn fileIndex(files: []const diff.File, path: []const u8) ?usize {
    for (files, 0..) |f, i| {
        if (std.mem.eql(u8, f.path, path)) return i;
    }
    return null;
}

fn location(w: *Io.Writer, f: Finding) !void {
    const p = f.path orelse return;
    if (f.line == 0) return w.print("{s}", .{p});
    try w.print("{s}:{d}", .{ p, f.line });
}

/// "3 findings: security 2, style 1" or "No findings yet".
fn writeCounts(w: *Io.Writer, r: Review) !void {
    if (r.findings.len == 0) return w.writeAll("No findings yet");
    try w.print("{d} finding{s}: ", .{ r.findings.len, if (r.findings.len == 1) "" else "s" });
    var i: usize = 0;
    while (i < r.findings.len) {
        const p = r.findings[i].perspective;
        var n: usize = 0;
        while (i < r.findings.len and std.mem.eql(u8, r.findings[i].perspective, p)) : (i += 1) n += 1;
        try w.print("{s}{s} {d}", .{ if (i == n) "" else ", ", p, n });
    }
}

// ── terminal ───────────────────────────────────────────────────────

const Style = struct {
    on: bool,
    fn s(self: Style, code: []const u8) []const u8 {
        return if (self.on) code else "";
    }
    fn reset(self: Style) []const u8 {
        return self.s("\x1b[0m");
    }
};

/// Findings with up to three diff lines above the line they are about,
/// after the unresolved findings of earlier reviews (`earlier`).
pub fn writeText(w: *Io.Writer, r: Review, earlier: []const Finding, color: bool) !void {
    const st: Style = .{ .on = color };
    try w.print("{s}Review #{s}{s}  {s}\n", .{ st.s("\x1b[1m"), r.id, st.reset(), if (r.done) "done" else "active" });
    for (r.issues) |i| try w.print("Issue: #{s}  (lh issue show {s})\n", .{ i, i });
    if (r.merged) |m| try w.print("Merged: {s}\n", .{m[0..@min(m.len, 10)]});
    try w.print("Verdict: {s}\n", .{r.verdict orelse "(none yet)"});
    try writeCounts(w, r);
    try w.writeAll("\n");

    if (earlier.len > 0) {
        try sectionTitle(w, st, "Unresolved from earlier reviews");
        try writeOpenList(w, earlier);
    }

    if (countPlaced(r, .general) > 0) {
        try sectionTitle(w, st, "General");
        for (r.findings, r.places) |f, p| if (p == .general) try textFinding(w, st, f, false);
    }

    for (r.files, 0..) |file, fi| {
        var any = false;
        for (r.places) |p| {
            if (placeFile(p) == fi) any = true;
        }
        if (!any) continue;
        try sectionTitle(w, st, file.path);
        for (r.findings, r.places) |f, p| {
            if (p == .file and p.file == fi) try textFinding(w, st, f, true);
        }

        // Findings on lines, in diff order; context is printed once.
        var last_hunk: ?usize = null;
        var last_line: usize = 0;
        for (file.hunks, 0..) |h, hi| {
            for (h.lines, 0..) |_, li| {
                var here = false;
                for (r.places) |p| {
                    if (p == .line and p.line.file == fi and p.line.hunk == hi and p.line.line == li) here = true;
                }
                if (!here) continue;
                var from = li -| 3;
                if (last_hunk != hi) {
                    try w.print("{s}{s}{s}\n", .{ st.s("\x1b[36m"), h.header, st.reset() });
                } else {
                    if (from <= last_line) from = last_line + 1;
                    if (from > last_line + 1) try w.writeAll("          ...\n");
                }
                for (h.lines[from .. li + 1]) |l| try textLine(w, st, l);
                last_hunk = hi;
                last_line = li;
                for (r.findings, r.places) |f, p| {
                    if (p == .line and p.line.file == fi and p.line.hunk == hi and p.line.line == li) try textFinding(w, st, f, false);
                }
            }
        }
    }

    if (countPlaced(r, .outside) > 0) {
        try sectionTitle(w, st, "Not in the diff");
        for (r.findings, r.places) |f, p| if (p == .outside) try textFinding(w, st, f, true);
    }
}

fn countPlaced(r: Review, tag: std.meta.Tag(Place)) usize {
    var n: usize = 0;
    for (r.places) |p| {
        if (p == tag) n += 1;
    }
    return n;
}

fn placeFile(p: Place) ?usize {
    return switch (p) {
        .file => |f| f,
        .line => |l| l.file,
        else => null,
    };
}

fn sectionTitle(w: *Io.Writer, st: Style, title: []const u8) !void {
    try w.print("\n{s}== {s} =={s}\n", .{ st.s("\x1b[1m"), title, st.reset() });
}

/// "  12   13 + text": old and new line numbers, blank where there is none.
fn textLine(w: *Io.Writer, st: Style, l: diff.Line) !void {
    if (l.kind == .note) return w.print("            {s}\n", .{l.text});
    const color, const sign: []const u8 = switch (l.kind) {
        .add => .{ st.s("\x1b[32m"), "+" },
        .del => .{ st.s("\x1b[31m"), "-" },
        else => .{ "", " " },
    };
    try w.writeAll(color);
    try lineNumber(w, l.old);
    try lineNumber(w, l.new);
    try w.print(" {s} {s}{s}\n", .{ sign, l.text, if (color.len > 0) st.reset() else "" });
}

fn lineNumber(w: *Io.Writer, n: u32) !void {
    if (n == 0) return w.writeAll("     ");
    try w.print("{d: >5}", .{n});
}

/// One line per finding: "review#001 security.2  src/a.zig:12  <first line>",
/// then how to resolve them.
pub fn writeOpenList(w: *Io.Writer, list: []const Finding) !void {
    for (list) |f| {
        try w.print("  review#{s} {s}.{d}  ", .{ f.review, f.perspective, f.n });
        if (f.path != null) {
            try location(w, f);
            try w.writeAll("  ");
        }
        try w.print("{s}\n", .{f.text[0 .. std.mem.findScalar(u8, f.text, '\n') orelse f.text.len]});
    }
    try w.writeAll("  Once handled: lh review resolve <review> <finding>... [--in <this review>] [--note <text>]\n");
}

fn textFinding(w: *Io.Writer, st: Style, f: Finding, with_location: bool) !void {
    try w.print("{s}>> [{s}.{d}]{s} ", .{ st.s("\x1b[1;33m"), f.perspective, f.n, st.reset() });
    if (f.resolved) |res| {
        try w.writeAll("(resolved");
        if (res.in) |in| try w.print(" in review#{s}", .{in});
        try w.writeAll(") ");
    }
    if (with_location and f.path != null) {
        try location(w, f);
        try w.writeAll("  ");
    }
    try indented(w, f.text, "   ");
    // Replies: "   | 2026-12-15 10:00:00  text".
    for (f.replies) |r| {
        try w.print("   | {s}  ", .{r.at});
        try indented(w, r.text, "   |   ");
    }
}

/// `text`, its lines after the first starting with `indent`.
fn indented(w: *Io.Writer, text: []const u8, indent: []const u8) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) try w.writeAll(indent);
        try w.print("{s}\n", .{line});
        first = false;
    }
}

// ── HTML ───────────────────────────────────────────────────────────

/// The page content: the whole diff with each finding under its line.
/// Files with findings are open; the others are folded.
/// References in the findings take their left-out parts from `ctx`.
/// The merge button, for an approved review not merged yet: it opens the
/// options and a button that runs `lh review merge`. Otherwise why not.
fn writeMergeForm(w: *Io.Writer, r: Review, csrf: []const u8, open: usize) !void {
    if (!r.done) return writeVerdictForm(w, r, csrf, open);
    if (r.merged != null) return;
    const branch = r.branch orelse return;
    const base = r.base orelse return;
    if (r.head == null) return;
    if (!std.mem.eql(u8, r.verdict orelse "", "approve")) {
        return w.writeAll("<p class=\"muted\">Merging needs an approve verdict.</p>\n");
    }
    try w.writeAll("<details class=\"merge\"><summary class=\"btn primary\">Merge&hellip;</summary>\n");
    try w.print("<form method=\"post\" action=\"/reviews/{d}/merge\">\n<input type=\"hidden\" name=\"csrf\" value=\"{s}\">\n<p>Merge ", .{ std.fmt.parseInt(u32, r.id, 10) catch 0, csrf });
    try html.branchLink(w, branch);
    try w.writeAll(" into ");
    try html.branchLink(w, base);
    if (r.issues.len > 0) {
        try w.writeAll(" and close");
        for (r.issues, 0..) |i, n| try w.print("{s} <a href=\"/issues/{d}\">#{s}</a>", .{ if (n > 0) "," else "", std.fmt.parseInt(u32, i, 10) catch 0, i });
    }
    try w.writeAll(
        \\.</p>
        \\<label><input type="checkbox" name="squash"> Squash into one commit</label>
        \\<label><input type="checkbox" name="keep_open"> Keep the issues open</label>
        \\<label><input type="checkbox" name="delete_branch"> Delete the branch (and its worktree)</label>
        \\<p><button type="submit" class="btn primary">Confirm merge</button></p>
        \\</form>
        \\</details>
        \\
    );
}

/// Verdict buttons for a review still open: `lh review verdict` or `cancel`.
/// `open`: unresolved findings, here and in earlier reviews.
fn writeVerdictForm(w: *Io.Writer, r: Review, csrf: []const u8, open: usize) !void {
    try w.print(
        \\<form class="verdict" method="post" action="/reviews/{d}/verdict">
        \\<input type="hidden" name="csrf" value="{s}">
        \\<button type="submit" name="verdict" value="approve" class="btn primary">Approve</button>
        \\<button type="submit" name="verdict" value="request-changes" class="btn danger">Request changes</button>
        \\<button type="submit" name="verdict" value="cancel" class="btn">Cancel review</button>
        \\
    , .{ std.fmt.parseInt(u32, r.id, 10) catch 0, csrf });
    if (open > 0) try w.print("<span class=\"warn\">{d} unresolved finding{s}; approving leaves {s} open.</span>\n", .{ open, if (open == 1) "" else "s", if (open == 1) "it" else "them" });
    try w.writeAll("</form>\n");
}

/// What a finding's Resolve and Reopen buttons need.
const Actions = struct {
    csrf: []const u8,
    /// The review whose page it is, where resolutions are recorded as made.
    page: []const u8,
};

/// Findings on file `fi` of the review.
fn countFile(r: Review, fi: usize) usize {
    var n: usize = 0;
    for (r.places) |p| {
        if (placeFile(p) == fi) n += 1;
    }
    return n;
}

/// Open the folded file a link such as "#f3" goes to.
const open_target_script =
    \\<script>
    \\(() => {
    \\  const open = () => {
    \\    const t = location.hash ? document.getElementById(location.hash.slice(1)) : null;
    \\    if (t && t.tagName === "DETAILS") t.open = true;
    \\  };
    \\  addEventListener("hashchange", open);
    \\  open();
    \\})();
    \\</script>
    \\
;

/// `issue_titles`: the title of each of `r.issues`, or null.
/// `csrf`: for the merge form.
/// `earlier`: unresolved findings of earlier reviews of the same issues.
pub fn writeHtml(arena: std.mem.Allocator, w: *Io.Writer, r: Review, earlier: []const Finding, issue_titles: []const ?[]const u8, ctx: refs.Context, csrf: []const u8) !void {
    const n = std.fmt.parseInt(u32, r.id, 10) catch 0;
    const state = if (r.merged != null) "merged" else if (r.done) "done" else "active";
    try w.print("<div class=\"head s-{s}\"><h1><span class=\"id\">#{s}</span>Review", .{ r.verdict orelse state, r.id });
    for (r.issues, issue_titles, 0..) |i, title, k| {
        try w.writeAll(if (k == 0) " of " else ", ");
        try w.print("<a href=\"/issues/{d}\">", .{std.fmt.parseInt(u32, i, 10) catch 0});
        try escaped(w, title orelse i);
        try w.writeAll("</a>");
    }
    try w.writeAll("</h1>\n<p class=\"sub\">");
    try html.label(w, state);
    if (r.verdict) |v| try html.label(w, v);
    if (r.branch) |b| {
        try w.writeAll("<span>");
        try html.branchLink(w, b);
        if (r.base) |base| {
            try w.writeAll(" into ");
            try html.branchLink(w, base);
        }
        if (r.merged) |m| try w.print(" <span class=\"muted\">merged as {s}</span>", .{m[0..@min(m.len, 10)]});
        try w.writeAll("</span>");
    }
    try w.writeAll("<span>");
    try writeCounts(w, r);
    try w.writeAll("</span></p></div>\n");
    try writeMergeForm(w, r, csrf, openCount(r) + earlier.len);
    const acts: Actions = .{ .csrf = csrf, .page = r.id };

    try w.writeAll("<div class=\"cols files-left\"><aside class=\"side\"><section>\n");
    if (r.files.len > 0) {
        const list = try arena.alloc(html.TreeFile, r.files.len);
        for (r.files, list, 0..) |file, *t, fi| t.* = .{
            .path = file.path,
            .href = try std.fmt.allocPrint(arena, "#f{d}", .{fi}),
            .change = @tagName(file.status),
            .count = countFile(r, fi),
        };
        try w.print("<h2>Changed files <span class=\"muted\">{d}</span></h2>\n", .{r.files.len});
        try html.writeFileTree(arena, w, list, true);
        try w.print("<a href=\"/reviews/{d}/files\">All files of the branch</a>\n", .{n});
        try w.writeAll(open_target_script);
    } else {
        try w.writeAll("<p class=\"muted\">The diff is empty.</p>\n");
    }
    try w.writeAll("</section></aside><div>\n");
    if (earlier.len > 0) {
        try w.print("<section class=\"group earlier\"><h2>Unresolved from earlier reviews <span class=\"muted\">{d}</span></h2>\n", .{earlier.len});
        for (earlier) |f| try htmlFinding(w, f, true, ctx, acts);
        try w.writeAll("</section>\n");
    }
    try writeBody(w, r, ctx, acts);
    try w.writeAll(reply_focus_script);
    if (r.findings.len + earlier.len > 0) try w.writeAll(walk_bar);
    if (!r.done) {
        try writeComposer(w, n, csrf, "", "Comment on the whole review");
        // The form a line's "+" button puts under that line.
        try w.writeAll("<template id=\"line-comment\">");
        try writeComposer(w, n, csrf, "", "Comment on this line");
        try w.writeAll("</template>\n" ++ line_comment_script);
    }
    try w.writeAll("</div></div>\n");
}

/// `lh review add`, from the page: `at` is "<path>:<line>", or empty for
/// the whole review. Line forms get a Cancel button from the script.
fn writeComposer(w: *Io.Writer, n: u32, csrf: []const u8, at: []const u8, prompt: []const u8) !void {
    try w.print(
        \\<form class="composer" method="post" action="/reviews/{d}/finding">
        \\<input type="hidden" name="csrf" value="{s}"><input type="hidden" name="at" value="
    , .{ n, csrf });
    try escaped(w, at);
    try w.print(
        \\">
        \\<textarea name="text" required aria-label="{s}" placeholder="{s} (Markdown)"></textarea>
        \\<div class="row"><span class="muted">Added as a finding; Claude Code reads it with <code>lh review show {d}</code>.</span>
        \\<span><label>Perspective <input name="perspective" value="human" required pattern="[A-Za-z0-9_\-]+"></label><button type="submit" class="btn primary">Comment</button></span></div>
        \\</form>
        \\
    , .{ prompt, prompt, n });
}

/// Prev and Next between the findings, in page order and round the ends.
/// Resolving one sends the next unresolved one's id as `next`, and the page
/// comes back at that one.
const walk_bar =
    \\<nav class="walk" aria-label="Comments"><button type="button" class="btn small" data-by="-1">Prev</button><span></span><button type="button" class="btn small" data-by="1">Next</button></nav>
    \\<script>
    \\(() => {
    \\  const all = [...document.querySelectorAll(".finding")];
    \\  const bar = document.querySelector("nav.walk");
    \\  const count = bar.querySelector("span");
    \\  count.textContent = all.length + (all.length === 1 ? " comment" : " comments");
    \\  const folded = (f) => f.closest("details.file:not([open])");
    \\  const top = (f) => (folded(f) || f).getBoundingClientRect().top;
    \\  let current = -1;
    \\  let stoppedAt = 0;
    \\  const go = (i) => {
    \\    const file = folded(all[i]);
    \\    if (file !== null) file.open = true;
    \\    all[i].scrollIntoView();
    \\    all.forEach((f, k) => f.classList.toggle("current", k === i));
    \\    history.replaceState(null, "", "#" + all[i].id);
    \\    count.textContent = i + 1 + " of " + all.length;
    \\    current = i;
    \\    stoppedAt = scrollY;
    \\  };
    \\  bar.addEventListener("click", (e) => {
    \\    const b = e.target.closest("button");
    \\    if (b === null) return;
    \\    const by = Number(b.dataset.by);
    \\    let i = current + by;
    \\    // Scrolled by hand since: go on from what is on the screen. A finding
    \\    // gone to has its top at 112px (scroll-margin-top).
    \\    if (current < 0 || Math.abs(scrollY - stoppedAt) > 2) {
    \\      i = by > 0 ? all.findIndex((f) => top(f) > 120) : all.findLastIndex((f) => top(f) < 104);
    \\      if (i === current) i += by;
    \\    }
    \\    if (i < 0 || i >= all.length) i = by > 0 ? 0 : all.length - 1;
    \\    go(i);
    \\  });
    \\  document.addEventListener("submit", (e) => {
    \\    if (!e.target.matches("form.resolve") || e.submitter?.value !== "resolve") return;
    \\    const i = all.indexOf(e.target.closest(".finding"));
    \\    const next = [...all.slice(i + 1), ...all.slice(0, i)].find((f) => !f.classList.contains("resolved"));
    \\    if (next === undefined) return;
    \\    const input = document.createElement("input");
    \\    input.type = "hidden";
    \\    input.name = "next";
    \\    input.value = next.id;
    \\    e.target.append(input);
    \\  });
    \\  // A reload keeps the place the reader scrolled to.
    \\  const linked = all.findIndex((f) => "#" + f.id === location.hash);
    \\  if (linked >= 0 && performance.getEntriesByType("navigation")[0]?.type !== "reload") go(linked);
    \\})();
    \\</script>
    \\
;

/// An opened Reply form takes the typing.
const reply_focus_script =
    \\<script>
    \\document.addEventListener("toggle", (e) => {
    \\  if (e.target.matches("details.reply") && e.target.open) e.target.querySelector("textarea").focus();
    \\}, true);
    \\</script>
    \\
;

const line_comment_script =
    \\<script>
    \\(() => {
    \\  const tpl = document.getElementById("line-comment");
    \\  document.addEventListener("click", (e) => {
    \\    const b = e.target.closest("button.addc");
    \\    if (b === null) return;
    \\    const tr = b.closest("tr");
    \\    const next = tr.nextElementSibling;
    \\    if (next !== null && next.dataset.at === b.dataset.at) return next.querySelector("textarea").focus();
    \\    const row = document.createElement("tr");
    \\    row.className = "note-row";
    \\    row.dataset.at = b.dataset.at;
    \\    const td = document.createElement("td");
    \\    td.colSpan = 3;
    \\    td.append(tpl.content.cloneNode(true));
    \\    td.querySelector("input[name=at]").value = b.dataset.at;
    \\    const cancel = document.createElement("button");
    \\    cancel.type = "button";
    \\    cancel.className = "btn";
    \\    cancel.textContent = "Cancel";
    \\    cancel.addEventListener("click", () => row.remove());
    \\    td.querySelector(".row > span:last-child").prepend(cancel);
    \\    row.append(td);
    \\    tr.after(row);
    \\    td.querySelector("textarea").focus();
    \\  });
    \\})();
    \\</script>
    \\
;

/// Findings and the diff, file by file.
fn writeBody(w: *Io.Writer, r: Review, ctx: refs.Context, acts: Actions) !void {

    if (countPlaced(r, .general) > 0) {
        try w.writeAll("<section class=\"group\"><h2>General</h2>\n");
        for (r.findings, r.places) |f, p| if (p == .general) try htmlFinding(w, f, false, ctx, acts);
        try w.writeAll("</section>\n");
    }

    for (r.files, 0..) |file, fi| {
        var n: usize = 0;
        for (r.places) |p| {
            if (placeFile(p) == fi) n += 1;
        }
        try w.print("<details id=\"f{d}\" class=\"file\"{s}><summary>", .{ fi, if (n > 0) " open" else "" });
        try escaped(w, file.path);
        if (file.old_path) |old| {
            try w.writeAll(" <span class=\"muted\">(renamed from ");
            try escaped(w, old);
            try w.writeAll(")</span>");
        }
        switch (file.status) {
            .added => try w.writeAll(" <span class=\"tag add\">new</span>"),
            .deleted => try w.writeAll(" <span class=\"tag del\">deleted</span>"),
            else => {},
        }
        if (n > 0) try w.print(" <span class=\"count\">{d}</span>", .{n});
        try w.writeAll("</summary>\n");

        for (r.findings, r.places) |f, p| {
            if (p == .file and p.file == fi) try htmlFinding(w, f, true, ctx, acts);
        }
        if (file.binary) {
            try w.writeAll("<p class=\"muted\">Binary file</p>\n");
        } else if (file.hunks.len == 0) {
            try w.writeAll("<p class=\"muted\">No text changes</p>\n");
        } else {
            try w.writeAll("<table class=\"diff\">\n");
            for (file.hunks, 0..) |h, hi| {
                try w.writeAll("<tr class=\"hunk\"><td></td><td></td><td>");
                try escaped(w, h.header);
                try w.writeAll("</td></tr>\n");
                for (h.lines, 0..) |l, li| {
                    try htmlLine(w, l, if (r.done) null else file.path);
                    for (r.findings, r.places) |f, p| {
                        if (p == .line and p.line.file == fi and p.line.hunk == hi and p.line.line == li) {
                            try w.writeAll("<tr class=\"note-row\"><td colspan=\"3\">");
                            try htmlFinding(w, f, false, ctx, acts);
                            try w.writeAll("</td></tr>\n");
                        }
                    }
                }
            }
            try w.writeAll("</table>\n");
        }
        try w.writeAll("</details>\n");
    }

    if (countPlaced(r, .outside) > 0) {
        try w.writeAll("<section class=\"group\"><h2>Not in the diff</h2>\n");
        for (r.findings, r.places) |f, p| if (p == .outside) try htmlFinding(w, f, true, ctx, acts);
        try w.writeAll("</section>\n");
    }
}

/// `path`: the file's path when its new lines take comments.
fn htmlLine(w: *Io.Writer, l: diff.Line, path: ?[]const u8) !void {
    const class, const sign = switch (l.kind) {
        .context => .{ "ctx", " " },
        .add => .{ "add", "+" },
        .del => .{ "del", "-" },
        .note => .{ "nonl", "" },
    };
    try w.print("<tr class=\"{s}\"><td class=\"n\">", .{class});
    if (path) |p| if (l.new > 0) {
        try w.writeAll("<button type=\"button\" class=\"addc\" data-at=\"");
        try escaped(w, p);
        try w.print(":{d}\" aria-label=\"Comment on line {d}\">+</button>", .{ l.new, l.new });
    };
    if (l.old > 0) try w.print("{d}", .{l.old});
    try w.writeAll("</td><td class=\"n\">");
    if (l.new > 0) try w.print("{d}", .{l.new});
    try w.print("</td><td class=\"code\">{s}", .{sign});
    try escaped(w, l.text);
    try w.writeAll("</td></tr>\n");
}

/// A finding, with a Resolve button, or how it was resolved and a Reopen
/// button. One from another review names that review.
fn htmlFinding(w: *Io.Writer, f: Finding, with_location: bool, ctx: refs.Context, acts: Actions) !void {
    const n = std.fmt.parseInt(u32, f.review, 10) catch 0;
    // The id, "c1-security.2", is what `serve.findingAnchor` goes back to.
    try w.print("<div id=\"c{d}-", .{n});
    try escaped(w, f.perspective);
    try w.print(".{d}\" class=\"finding p{d}{s}\"><div class=\"fhead\"><span class=\"badge\">", .{ f.n, std.hash.Fnv1a_32.hash(f.perspective) % 6, if (f.resolved != null) " resolved" else "" });
    try escaped(w, f.perspective);
    try w.print(".{d}</span>", .{f.n});
    if (!std.mem.eql(u8, f.review, acts.page)) try w.print(" <a href=\"/reviews/{d}\">review#{s}</a>", .{ n, f.review });
    if (with_location and f.path != null) {
        var buf: [512]u8 = undefined;
        var fw: Io.Writer = .fixed(&buf);
        location(&fw, f) catch {};
        // The file as it is on the reviewed branch.
        if (ctx.branch) |branch| {
            try w.writeAll(" <a class=\"loc\" href=\"");
            try refs.writeBlobHref(w, branch, f.path orelse "", f.line, f.line);
            try w.writeAll("\">");
            try escaped(w, fw.buffered());
            try w.writeAll("</a>");
        } else {
            try w.writeAll(" <span class=\"loc\">");
            try escaped(w, fw.buffered());
            try w.writeAll("</span>");
        }
    }
    // `lh review resolve` / `unresolve`.
    try w.print(
        \\<form class="resolve" method="post" action="/reviews/{d}/resolve"><input type="hidden" name="csrf" value="{s}"><input type="hidden" name="in" value="{s}"><input type="hidden" name="finding" value="
    , .{ n, acts.csrf, acts.page });
    try escaped(w, f.perspective);
    try w.print(".{d}\">", .{f.n});
    if (f.resolved) |res| {
        try w.writeAll("<span class=\"label s-approve\">resolved</span>");
        if (res.in) |in| try w.print(" <span class=\"muted\">in <a href=\"/reviews/{d}\">review#{s}</a></span>", .{ std.fmt.parseInt(u32, in, 10) catch 0, in });
        try w.writeAll("<button type=\"submit\" name=\"do\" value=\"unresolve\" class=\"btn small\">Reopen</button>");
    } else {
        try w.writeAll("<button type=\"submit\" name=\"do\" value=\"resolve\" class=\"btn small\">Resolve</button>");
    }
    try w.writeAll("</form></div>\n<div class=\"text\">");
    try html.inline_(w, f.text, ctx);
    try w.writeAll("</div>\n");
    if (f.replies.len > 0) {
        try w.writeAll("<ul class=\"replies\">\n");
        for (f.replies) |r| {
            try w.writeAll("<li><span class=\"when\">");
            try escaped(w, r.at);
            try w.writeAll("</span><div class=\"text\">");
            try html.inline_(w, r.text, ctx);
            try w.writeAll("</div></li>\n");
        }
        try w.writeAll("</ul>\n");
    }
    // `lh review reply`.
    try w.print(
        \\<details class="reply"><summary class="btn small">Reply</summary>
        \\<form class="composer" method="post" action="/reviews/{d}/reply"><input type="hidden" name="csrf" value="{s}"><input type="hidden" name="in" value="{s}"><input type="hidden" name="finding" value="
    , .{ n, acts.csrf, acts.page });
    try escaped(w, f.perspective);
    try w.print(
        \\.{d}">
        \\<textarea name="text" required aria-label="Reply" placeholder="Reply (Markdown)"></textarea>
        \\<div class="row"><span class="muted">Claude Code reads it with <code>lh review show {s}</code>.</span><button type="submit" class="btn primary">Reply</button></div>
        \\</form></details>
        \\</div>
        \\
    , .{ f.n, f.review });
}

const escaped = html.escaped;
