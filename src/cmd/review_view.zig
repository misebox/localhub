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
};

/// Where a finding is shown.
pub const Place = union(enum) {
    general,
    /// Its file is not in the diff.
    outside,
    /// The whole file, or a line outside the diff's hunks: shown above the file's diff.
    file: usize,
    line: struct { file: usize, hunk: usize, line: usize },
};

/// In a review directory: "---\nissue: 001\nbase: main\ncreated: ...\n---\n",
/// written by `lh review start`. Older reviews have none.
pub const info_file = "info";

pub const Review = struct {
    id: []const u8,
    done: bool,
    verdict: ?[]const u8,
    /// The issue it reviews, such as "001", or null.
    issue: ?[]const u8,
    /// The branch it reviewed; null in reviews older than lh 0.3.
    branch: ?[]const u8,
    created: ?[]const u8,
    files: []const diff.File,
    findings: []const Finding,
    places: []const Place,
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
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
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

    const patch = dir.readFileAlloc(io, "diff.patch", arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };
    const files = try diff.parse(arena, patch);

    const places = try arena.alloc(Place, findings.items.len);
    for (findings.items, places) |f, *p| p.* = place(files, f);

    const info = try readInfo(arena, io, dir);
    return .{ .id = id, .done = done, .verdict = verdict, .issue = info.issue, .branch = info.branch, .created = info.created, .files = files, .findings = findings.items, .places = places };
}

pub const Info = struct { issue: ?[]const u8 = null, branch: ?[]const u8 = null, created: ?[]const u8 = null };

/// The review's info file; all null if it has none.
pub fn readInfo(arena: std.mem.Allocator, io: Io, dir: Io.Dir) !Info {
    const info = dir.readFileAlloc(io, info_file, arena, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    return .{ .issue = nonEmpty(info, "issue"), .branch = nonEmpty(info, "branch"), .created = nonEmpty(info, "created") };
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
            const issue = info.issue orelse continue;
            if (!std.mem.eql(u8, issue, issue_id)) continue;
            const summary = dir.readFileAlloc(io, "summary.md", arena, .limited(1 << 16)) catch null;
            try list.append(arena, .{
                .id = try arena.dupe(u8, entry.name),
                .done = std.mem.eql(u8, state, "done"),
                .verdict = if (summary) |s| issues.frontmatterField(s, "verdict") else null,
                .created = info.created,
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

/// Findings with up to three diff lines above the line they are about.
pub fn writeText(w: *Io.Writer, r: Review, color: bool) !void {
    const st: Style = .{ .on = color };
    try w.print("{s}Review #{s}{s}  {s}\n", .{ st.s("\x1b[1m"), r.id, st.reset(), if (r.done) "done" else "active" });
    if (r.issue) |i| try w.print("Issue: #{s}  (lh issue show {s})\n", .{ i, i });
    try w.print("Verdict: {s}\n", .{r.verdict orelse "(none yet)"});
    try writeCounts(w, r);
    try w.writeAll("\n");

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

fn textFinding(w: *Io.Writer, st: Style, f: Finding, with_location: bool) !void {
    try w.print("{s}>> [{s}]{s} ", .{ st.s("\x1b[1;33m"), f.perspective, st.reset() });
    if (with_location and f.path != null) {
        try location(w, f);
        try w.writeAll("  ");
    }
    var lines = std.mem.splitScalar(u8, f.text, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) try w.writeAll("   ");
        try w.print("{s}\n", .{line});
        first = false;
    }
}

// ── HTML ───────────────────────────────────────────────────────────

/// The page content: the whole diff with each finding under its line.
/// Files with findings are open; the others are folded.
/// References in the findings take their left-out parts from `ctx`.
pub fn writeHtml(w: *Io.Writer, r: Review, issue_title: ?[]const u8, ctx: refs.Context) !void {
    try w.print("<h1>Review #{s} ", .{r.id});
    try html.label(w, if (r.done) "done" else "active");
    if (r.verdict) |v| {
        try w.writeAll(" ");
        try html.label(w, v);
    }
    try w.writeAll("</h1>\n");
    if (r.issue) |i| {
        try w.print("<p>Issue <a href=\"/issues/{d}\">#{s}", .{ std.fmt.parseInt(u32, i, 10) catch 0, i });
        if (issue_title) |t| {
            try w.writeAll(" ");
            try escaped(w, t);
        }
        try w.writeAll("</a></p>\n");
    }
    if (r.branch) |b| {
        try w.writeAll("<p>Branch ");
        try html.branchLink(w, b);
        try w.writeAll("</p>\n");
    }
    try w.writeAll("<p class=\"muted\">");
    try writeCounts(w, r);
    try w.writeAll("</p>\n");

    if (r.files.len > 0) {
        try w.writeAll("<ul class=\"files\">\n");
        for (r.files, 0..) |file, fi| {
            var n: usize = 0;
            for (r.places) |p| {
                if (placeFile(p) == fi) n += 1;
            }
            try w.print("<li><a href=\"#f{d}\">", .{fi});
            try escaped(w, file.path);
            try w.writeAll("</a>");
            if (n > 0) try w.print(" <span class=\"count\">{d}</span>", .{n});
            try w.writeAll("</li>\n");
        }
        try w.writeAll("</ul>\n");
    } else {
        try w.writeAll("<p class=\"muted\">The diff is empty.</p>\n");
    }

    if (countPlaced(r, .general) > 0) {
        try w.writeAll("<section class=\"group\"><h2>General</h2>\n");
        for (r.findings, r.places) |f, p| if (p == .general) try htmlFinding(w, f, false, ctx);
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
            if (p == .file and p.file == fi) try htmlFinding(w, f, true, ctx);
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
                    try htmlLine(w, l);
                    for (r.findings, r.places) |f, p| {
                        if (p == .line and p.line.file == fi and p.line.hunk == hi and p.line.line == li) {
                            try w.writeAll("<tr class=\"note-row\"><td colspan=\"3\">");
                            try htmlFinding(w, f, false, ctx);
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
        for (r.findings, r.places) |f, p| if (p == .outside) try htmlFinding(w, f, true, ctx);
        try w.writeAll("</section>\n");
    }
}

fn htmlLine(w: *Io.Writer, l: diff.Line) !void {
    const class, const sign = switch (l.kind) {
        .context => .{ "ctx", " " },
        .add => .{ "add", "+" },
        .del => .{ "del", "-" },
        .note => .{ "nonl", "" },
    };
    try w.print("<tr class=\"{s}\"><td class=\"n\">", .{class});
    if (l.old > 0) try w.print("{d}", .{l.old});
    try w.writeAll("</td><td class=\"n\">");
    if (l.new > 0) try w.print("{d}", .{l.new});
    try w.print("</td><td class=\"code\">{s}", .{sign});
    try escaped(w, l.text);
    try w.writeAll("</td></tr>\n");
}

fn htmlFinding(w: *Io.Writer, f: Finding, with_location: bool, ctx: refs.Context) !void {
    try w.print("<div class=\"finding p{d}\"><span class=\"badge\">", .{std.hash.Fnv1a_32.hash(f.perspective) % 6});
    try escaped(w, f.perspective);
    try w.writeAll("</span>");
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
    try w.writeAll("<div class=\"text\">");
    try html.inline_(w, f.text, ctx);
    try w.writeAll("</div></div>\n");
}

const escaped = html.escaped;
