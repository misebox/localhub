//! What happened to an issue, for its timeline: one line per event in
//! .localhub/issues/log/<id>.log, "<time>\t<kind>\t<detail>". Comments are
//! not here; they stay in the issue file.

const std = @import("std");
const Io = std.Io;
const date = @import("date.zig");
const files = @import("files.zig");
const html = @import("html.zig");
const paths = @import("paths.zig");

pub const dir = paths.localhub_dir ++ "/issues/log";

pub const Event = struct {
    /// "2026-12-15T10:32:05", or a date for events taken from older records.
    at: []const u8,
    kind: Kind,
    detail: []const u8,
};

pub const Kind = enum {
    created,
    /// detail: the branch
    started,
    /// detail: the branch
    linked,
    /// detail: the reason
    blocked,
    unblocked,
    closed,
    /// detail: the review id
    review_started,
    /// detail: "<review id> <approve|request-changes|cancelled>"
    review_verdict,
    /// detail: the review id
    review_linked,
    /// detail: the review id
    review_unlinked,
    /// detail: "<review id> <commit> <branch> <base>"
    merged,
};

/// Append an event to issue `id`'s log ("003").
pub fn record(allocator: std.mem.Allocator, io: Io, id: []const u8, kind: Kind, detail: []const u8) !void {
    try Io.Dir.cwd().createDirPath(io, dir);
    const clean = try allocator.dupe(u8, detail);
    defer allocator.free(clean);
    for (clean) |*c| {
        if (c.* == '\t' or c.* == '\n' or c.* == '\r') c.* = ' ';
    }
    const path = try logPath(allocator, id);
    defer allocator.free(path);
    const line = try std.fmt.allocPrint(allocator, "{s}\t{s}\t{s}\n", .{ &date.timestamp(allocator, io), @tagName(kind), clean });
    defer allocator.free(line);
    try files.appendOrCreate(io, path, line);
}

/// Issue `id`'s events, oldest first. Lines lh does not know are skipped.
pub fn read(arena: std.mem.Allocator, io: Io, id: []const u8) ![]Event {
    const path = try logPath(arena, id);
    const text = try files.readOptional(io, arena, path, 16 << 20) orelse return &.{};
    var list: std.ArrayList(Event) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        const at = fields.next() orelse continue;
        const kind = std.meta.stringToEnum(Kind, fields.next() orelse continue) orelse continue;
        try list.append(arena, .{ .at = at, .kind = kind, .detail = fields.rest() });
    }
    return list.items;
}

/// Delete issue `id`'s log, if there is one.
pub fn remove(allocator: std.mem.Allocator, io: Io, id: []const u8) !void {
    const path = try logPath(allocator, id);
    defer allocator.free(path);
    Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

fn logPath(allocator: std.mem.Allocator, id: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}.log", .{ dir, id });
}

// ── timeline ───────────────────────────────────────────────────────

pub const Item = union(enum) {
    event: Event,
    /// n counts from 1 in file order; `lh issue uncomment` takes it.
    comment: struct { n: usize, c: Comment },

    fn at(self: Item) []const u8 {
        return switch (self) {
            .event => |e| e.at,
            .comment => |c| c.c.at,
        };
    }
};

/// A review of the issue, for issues and reviews older than the log.
pub const ReviewRef = struct { id: []const u8, created: ?[]const u8 };

/// Events and comments in time order. Issues and reviews from before the
/// log get their creation from `created` and the reviews' dates.
pub fn timeline(arena: std.mem.Allocator, events: []const Event, comments: []const Comment, created: ?[]const u8, reviews: []const ReviewRef) ![]Item {
    var list: std.ArrayList(Item) = .empty;
    var has_created = false;
    for (events) |e| {
        if (e.kind == .created) has_created = true;
        try list.append(arena, .{ .event = e });
    }
    if (!has_created) {
        if (created) |c| try list.append(arena, .{ .event = .{ .at = c, .kind = .created, .detail = "" } });
    }
    for (reviews) |r| {
        const logged = for (events) |e| {
            if ((e.kind == .review_started or e.kind == .review_linked) and std.mem.eql(u8, e.detail, r.id)) break true;
        } else false;
        if (logged) continue;
        const c = r.created orelse continue;
        try list.append(arena, .{ .event = .{ .at = c, .kind = .review_started, .detail = r.id } });
    }
    for (comments, 1..) |c, n| try list.append(arena, .{ .comment = .{ .n = n, .c = c } });
    // Stable, so items at the same time keep the order above.
    std.mem.sort(Item, list.items, {}, struct {
        fn lt(_: void, a: Item, b: Item) bool {
            return timeLess(a.at(), b.at());
        }
    }.lt);
    return list.items;
}

/// Compare "2026-12-15T10:32:05" and "2026-12-15 10:32:05" as times.
fn timeLess(a: []const u8, b: []const u8) bool {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| {
        const xx = if (x == ' ') 'T' else x;
        const yy = if (y == ' ') 'T' else y;
        if (xx != yy) return xx < yy;
    }
    return a.len < b.len;
}

/// What an event says, as text or as HTML with links.
pub fn writeEvent(w: *Io.Writer, e: Event, as_html: bool) !void {
    switch (e.kind) {
        .created => try w.writeAll("created the issue"),
        .started => try withBranch(w, "started work on ", e.detail, as_html),
        .linked => try withBranch(w, "linked the branch ", e.detail, as_html),
        .blocked => {
            try w.writeAll("blocked: ");
            try plain(w, e.detail, as_html);
        },
        .unblocked => try w.writeAll("unblocked"),
        .closed => try w.writeAll("closed"),
        .review_started, .review_linked, .review_unlinked => {
            try reviewRef(w, e.detail, as_html);
            try w.writeAll(switch (e.kind) {
                .review_started => " started",
                .review_linked => " linked to this issue",
                else => " unlinked from this issue",
            });
        },
        .review_verdict => {
            var it = std.mem.splitScalar(u8, e.detail, ' ');
            try reviewRef(w, it.next() orelse "", as_html);
            const verdict = it.rest();
            if (as_html) {
                try w.writeAll(" ");
                try html.label(w, verdict);
            } else {
                try w.print(": {s}", .{verdict});
            }
        },
        .merged => {
            var it = std.mem.splitScalar(u8, e.detail, ' ');
            const review = it.next() orelse "";
            const commit = it.next() orelse "";
            const branch = it.next() orelse "";
            const base = it.next() orelse "";
            try w.writeAll("merged ");
            try reviewRef(w, review, as_html);
            try withBranch(w, ": ", branch, as_html);
            try withBranch(w, " into ", base, as_html);
            try w.print(" ({s})", .{commit[0..@min(commit.len, 10)]});
        },
    }
}

/// `before` and a branch name, linked to the branch's files in HTML.
fn withBranch(w: *Io.Writer, before: []const u8, branch: []const u8, as_html: bool) !void {
    try w.writeAll(before);
    if (as_html) try html.branchLink(w, branch) else try w.writeAll(branch);
}

/// `s` as it is, escaped in HTML.
fn plain(w: *Io.Writer, s: []const u8, as_html: bool) !void {
    if (as_html) try html.escaped(w, s) else try w.writeAll(s);
}

/// "review#2", linked to its page in HTML.
fn reviewRef(w: *Io.Writer, id: []const u8, as_html: bool) !void {
    const n = std.fmt.parseInt(u32, id, 10) catch return plain(w, id, as_html);
    if (as_html) {
        try w.print("<a class=\"ref\" href=\"/reviews/{d}\">review#{d}</a>", .{ n, n });
    } else {
        try w.print("review#{d}", .{n});
    }
}

test timeline {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const events = [_]Event{
        .{ .at = "2026-12-15T10:00:00", .kind = .started, .detail = "feature/x" },
        .{ .at = "2026-12-15T11:00:00", .kind = .review_started, .detail = "002" },
    };
    const comments = [_]Comment{.{ .at = "2026-12-15 10:30:00", .text = "hi", .start = 0, .end = 0 }};
    const reviews = [_]ReviewRef{ .{ .id = "001", .created = "2026-12-14" }, .{ .id = "002", .created = "2026-12-15" } };
    const items = try timeline(arena, &events, &comments, "2026-12-14", &reviews);
    try std.testing.expectEqual(@as(usize, 5), items.len);
    try std.testing.expectEqual(Kind.created, items[0].event.kind);
    try std.testing.expectEqualStrings("001", items[1].event.detail);
    try std.testing.expectEqual(Kind.started, items[2].event.kind);
    try std.testing.expectEqual(@as(usize, 1), items[3].comment.n);
    try std.testing.expectEqualStrings("002", items[4].event.detail);

    var buf: [128]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try writeEvent(&w, .{ .at = "", .kind = .review_verdict, .detail = "002 approve" }, false);
    try std.testing.expectEqualStrings("review#2: approve", w.buffered());
}

/// "2026-12-15T10:32:05" -> "2026-12-15 10:32:05"; a date is padded with spaces.
pub fn displayTime(at: []const u8) [19]u8 {
    var out: [19]u8 = @splat(' ');
    const n = @min(at.len, out.len);
    @memcpy(out[0..n], at[0..n]);
    if (n > 10 and out[10] == 'T') out[10] = ' ';
    return out;
}

/// A comment in an issue file: a "### 2026-12-15" or "### 2026-12-15 10:32:05"
/// section, as `lh issue comment` appends them.
pub const Comment = struct {
    /// From the heading: "2026-12-15" or "2026-12-15 10:32:05".
    at: []const u8,
    text: []const u8,
    /// The bytes to remove to delete it, its leading blank line included.
    start: usize,
    end: usize,
};

/// The text before the first comment or "### auto" section, and the comments.
pub const Split = struct {
    head: []const u8,
    comments: []const Comment,
};

pub fn splitComments(arena: std.mem.Allocator, content: []const u8) !Split {
    // A comment being read: its time, where it starts, where its text starts.
    const Open = struct { at: []const u8, start: usize, body: usize };
    var list: std.ArrayList(Comment) = .empty;
    var head_end: ?usize = null;
    var open: ?Open = null;
    var pos: usize = 0;
    while (true) {
        const nl = std.mem.findScalarPos(u8, content, pos, '\n') orelse content.len;
        const line = std.mem.trimEnd(u8, content[pos..nl], "\r");
        const heading: []const u8 = if (std.mem.startsWith(u8, line, "### ")) line[4..] else "";
        const time = commentTime(heading);
        if (time != null or std.mem.eql(u8, heading, "auto")) {
            // The section starts at the blank line before its heading.
            const start = if (pos > 0 and content[pos - 1] == '\n') pos - 1 else pos;
            if (head_end == null) head_end = start;
            if (open) |o| try list.append(arena, finish(content, o.at, o.start, o.body, start));
            open = if (time) |t| .{ .at = t, .start = start, .body = @min(nl + 1, content.len) } else null;
        }
        if (nl == content.len) break;
        pos = nl + 1;
    }
    if (open) |o| try list.append(arena, finish(content, o.at, o.start, o.body, content.len));
    return .{ .head = content[0 .. head_end orelse content.len], .comments = list.items };
}

fn finish(content: []const u8, at: []const u8, start: usize, body: usize, end: usize) Comment {
    return .{ .at = at, .text = std.mem.trim(u8, content[body..end], " \r\n"), .start = start, .end = end };
}

/// "2026-12-15" or "2026-12-15 10:32:05" from a heading, or null.
fn commentTime(heading: []const u8) ?[]const u8 {
    const h = std.mem.trim(u8, heading, " ");
    if (h.len < 10) return null;
    for (h[0..10], 0..) |c, i| {
        const ok = if (i == 4 or i == 7) c == '-' else std.ascii.isDigit(c);
        if (!ok) return null;
    }
    if (h.len == 10) return h;
    if (h.len == 19 and h[10] == ' ' and h[13] == ':' and h[16] == ':') return h;
    return null;
}

test splitComments {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const doc = "# T\n\n## Description\n\nx\n### Notes\n\ny\n\n### 2026-12-14\n\nold one\n\n### auto\n\nEdited 1 file:\n- a\n\n### 2026-12-15 10:32:05\n\nnew\none\n";
    const s = try splitComments(arena_state.allocator(), doc);
    try std.testing.expectEqualStrings("# T\n\n## Description\n\nx\n### Notes\n\ny\n", s.head);
    try std.testing.expectEqual(@as(usize, 2), s.comments.len);
    try std.testing.expectEqualStrings("2026-12-14", s.comments[0].at);
    try std.testing.expectEqualStrings("old one", s.comments[0].text);
    try std.testing.expectEqualStrings("2026-12-15 10:32:05", s.comments[1].at);
    try std.testing.expectEqualStrings("new\none", s.comments[1].text);
    // Removing a comment leaves the file as it was before it was added.
    const c = s.comments[1];
    try std.testing.expectEqualStrings("\n### 2026-12-15 10:32:05\n\nnew\none\n", doc[c.start..c.end]);
}

test displayTime {
    try std.testing.expectEqualStrings("2026-12-15 10:32:05", &displayTime("2026-12-15T10:32:05"));
    try std.testing.expectEqualStrings("2026-12-15 10:32:05", &displayTime("2026-12-15 10:32:05"));
    try std.testing.expectEqualStrings("2026-12-15         ", &displayTime("2026-12-15"));
}
