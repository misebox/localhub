//! The pages `lh serve` shows: built from .localhub/ on every request, so
//! they are always current. `--web` on other commands opens one of them in
//! the running server.

const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const html = @import("../lib/html.zig");
const issues = @import("../lib/issues.zig");
const paths = @import("../lib/paths.zig");
const issue_cmd = @import("issue.zig");
const view = @import("review_view.zig");

const lh = paths.localhub_dir;
/// "<port> <token>\n" of the last `lh serve`. The token is kept, so open
/// pages keep working after a restart on the same port.
pub const state_path = lh ++ "/tmp/serve";
const active_dir = lh ++ "/reviews/active";
const done_dir = lh ++ "/reviews/done";

pub const Target = union(enum) {
    home,
    issues,
    issue: []const u8,
    reviews,
    review: []const u8,
};

pub const Options = struct {
    web: bool = false,
    no_open: bool = false,
};

/// `args` without --web and --no-open, which set the options.
/// Caller frees `rest`.
pub fn takeOptions(allocator: std.mem.Allocator, io: Io, args: []const [:0]const u8) !struct { options: Options, rest: []const [:0]const u8 } {
    var options: Options = .{};
    var rest: std.ArrayList([:0]const u8) = .empty;
    errdefer rest.deinit(allocator);
    for (args) |a| {
        if (std.mem.eql(u8, a, "--web")) {
            options.web = true;
        } else if (std.mem.eql(u8, a, "--no-open")) {
            options.no_open = true;
        } else {
            try rest.append(allocator, a);
        }
    }
    if (options.no_open and !options.web) cli.fail(io, "--no-open applies to --web", .{});
    return .{ .options = options, .rest = try rest.toOwnedSlice(allocator) };
}

pub const State = struct { port: u16, token: []const u8 };

/// The last `lh serve`'s port and token, or null.
pub fn readState(arena: std.mem.Allocator, io: Io) !?State {
    const text = try files.readOptional(io, arena, state_path, 256) orelse return null;
    var it = std.mem.tokenizeAny(u8, text, " \n");
    const port = std.fmt.parseInt(u16, it.next() orelse return null, 10) catch return null;
    const token = it.next() orelse return null;
    if (token.len == 0) return null;
    return .{ .port = port, .token = token };
}

pub fn pageName(arena: std.mem.Allocator, target: Target) ![]const u8 {
    return switch (target) {
        .home => "index.html",
        .issues => "issues.html",
        .reviews => "reviews.html",
        .issue => |id| try std.fmt.allocPrint(arena, "issue-{s}.html", .{id}),
        .review => |id| try std.fmt.allocPrint(arena, "review-{s}.html", .{id}),
    };
}

/// Open the `target` page in the running `lh serve`, or print its URL with `no_open`.
pub fn open(gpa: std.mem.Allocator, io: Io, target: Target, no_open: bool) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const state = try readState(arena, io) orelse
        cli.fail(io, "lh serve is not running; start it in another terminal with `lh serve`", .{});
    if (!isServing(arena, io, state)) {
        cli.fail(io, "lh serve is not running; start it in another terminal with `lh serve`", .{});
    }
    const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/{s}/{s}", .{ state.port, state.token, try pageName(arena, target) });
    try cli.print(io, "{s}\n", .{url});
    if (no_open) return;
    if (!html.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});
}

/// Whether this project's `lh serve` answers on the state's port.
pub fn isServing(arena: std.mem.Allocator, io: Io, state: State) bool {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(state.port) };
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    defer stream.close(io);
    var wbuf: [256]u8 = undefined;
    var sw = stream.writer(io, &wbuf);
    sw.interface.print("GET /{s}/_state HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", .{state.token}) catch return false;
    sw.interface.flush() catch return false;
    var rbuf: [256]u8 = undefined;
    var sr = stream.reader(io, &rbuf);
    const line = sr.interface.takeDelimiterExclusive('\n') catch return false;
    _ = arena;
    return std.mem.startsWith(u8, line, "HTTP/1.1 200") or std.mem.startsWith(u8, line, "HTTP/1.0 200");
}

/// The page at `name` ("index.html", "issue-001.html", ...), or null if
/// there is none. Built from .localhub/ now.
pub fn render(arena: std.mem.Allocator, io: Io, name: []const u8) !?[]const u8 {
    // Freed with the arena.
    const cfg = try config_mod.read(arena, io, config_mod.path);
    const site: Site = .{
        .repository = cfg.repository_name,
        .base_branch = cfg.base_branch,
        .issues = try loadIssues(arena, io),
        .reviews = try loadReviews(arena, io),
    };

    if (name.len == 0 or std.mem.eql(u8, name, "index.html")) return try page(arena, io, "Overview", site, .home, writeHome);
    if (std.mem.eql(u8, name, "issues.html")) return try page(arena, io, "Issues", site, .issues, writeIssueList);
    if (std.mem.eql(u8, name, "reviews.html")) return try page(arena, io, "Reviews", site, .reviews, writeReviewList);
    if (idIn(name, "issue-")) |id| {
        for (site.issues) |i| {
            if (std.mem.eql(u8, i.id, id)) return try one(arena, site, .issues, i, writeIssuePage);
        }
    }
    if (idIn(name, "review-")) |id| {
        for (site.reviews) |r| {
            if (std.mem.eql(u8, r.id, id)) return try one(arena, site, .reviews, r, writeReviewPage);
        }
    }
    return null;
}

/// "issue-001.html" -> "001" for prefix "issue-".
fn idIn(name: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, name, prefix) or !std.mem.endsWith(u8, name, ".html")) return null;
    const id = name[prefix.len .. name.len - ".html".len];
    if (id.len == 0) return null;
    for (id) |c| if (!std.ascii.isDigit(c)) return null;
    return id;
}

/// A value that changes when an issue, review or the config changes: the
/// pages poll it and reload. Caller owns nothing; uses `arena`.
pub fn fingerprint(arena: std.mem.Allocator, io: Io) ![]const u8 {
    var h = std.hash.Wyhash.init(0);
    for ([_][]const u8{ issues.open_dir, issues.blocked_dir, issues.closed_dir, active_dir, done_dir }) |dir_path| {
        try hashTree(io, &h, dir_path, 2);
    }
    if (Io.Dir.cwd().statFile(io, config_mod.path, .{})) |st| {
        h.update(std.mem.asBytes(&st.mtime.nanoseconds));
    } else |_| {}
    return std.fmt.allocPrint(arena, "{x}", .{h.final()});
}

fn hashTree(io: Io, h: *std.hash.Wyhash, dir_path: []const u8, depth: u8) !void {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    try hashDir(io, h, dir, depth);
}

fn hashDir(io: Io, h: *std.hash.Wyhash, dir: Io.Dir, depth: u8) !void {
    var iter = dir.iterate();
    while (try iter.next(io)) |entry| {
        h.update(entry.name);
        if (entry.kind == .directory) {
            if (depth == 0) continue;
            var sub = dir.openDir(io, entry.name, .{ .iterate = true }) catch continue;
            defer sub.close(io);
            try hashDir(io, h, sub, depth - 1);
        } else {
            const st = dir.statFile(io, entry.name, .{}) catch continue;
            h.update(std.mem.asBytes(&st.mtime.nanoseconds));
            h.update(std.mem.asBytes(&st.size));
        }
    }
}

const Site = struct {
    repository: []const u8,
    base_branch: []const u8,
    issues: []const Issue,
    reviews: []const view.Review,
};

const Issue = struct {
    id: []const u8,
    title: []const u8,
    status: []const u8,
    path: []const u8,
    content: []const u8,
    /// "#003, #005": dependencies that are not closed. Empty when closed.
    waiting: []const u8,
};

fn loadIssues(arena: std.mem.Allocator, io: Io) ![]Issue {
    var list: std.ArrayList(Issue) = .empty;
    for ([_][]const u8{ issues.open_dir, issues.blocked_dir, issues.closed_dir }) |dir_path| {
        var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };
        defer dir.close(io);
        const status = std.fs.path.basename(dir_path);
        var iter = dir.iterate();
        while (try iter.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".md")) continue;
            const name = try arena.dupe(u8, entry.name);
            const dash = std.mem.findScalar(u8, name, '-') orelse continue;
            const content = try dir.readFileAlloc(io, name, arena, .limited(16 << 20));
            const closed = std.mem.eql(u8, dir_path, issues.closed_dir);
            try list.append(arena, .{
                .id = name[0..dash],
                .title = issues.frontmatterField(content, "title") orelse name[dash + 1 .. name.len - 3],
                .status = status,
                .path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir_path, name }),
                .content = content,
                .waiting = if (closed) "" else try issue_cmd.waitingFor(arena, io, content),
            });
        }
    }
    std.mem.sort(Issue, list.items, {}, struct {
        fn lt(_: void, a: Issue, b: Issue) bool {
            return idNumber(a.id) < idNumber(b.id);
        }
    }.lt);
    return list.items;
}

fn loadReviews(arena: std.mem.Allocator, io: Io) ![]view.Review {
    var list: std.ArrayList(view.Review) = .empty;
    for ([_][]const u8{ active_dir, done_dir }) |parent| {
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
            try list.append(arena, try view.load(arena, io, review_dir, id, std.mem.eql(u8, parent, done_dir)));
        }
    }
    std.mem.sort(view.Review, list.items, {}, struct {
        fn lt(_: void, a: view.Review, b: view.Review) bool {
            return idNumber(a.id) < idNumber(b.id);
        }
    }.lt);
    return list.items;
}

fn idNumber(id: []const u8) u32 {
    return std.fmt.parseInt(u32, id, 10) catch 0;
}

fn page(arena: std.mem.Allocator, io: Io, title: []const u8, site: Site, section: html.Section, body: fn (*Io.Writer, std.mem.Allocator, Io, Site) anyerror!void) ![]const u8 {
    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try html.pageStart(w, title, site.repository, section);
    try body(w, arena, io, site);
    try html.pageEnd(w);
    return aw.written();
}

fn one(arena: std.mem.Allocator, site: Site, section: html.Section, item: anytype, body: fn (*Io.Writer, std.mem.Allocator, Site, @TypeOf(item)) anyerror!void) ![]const u8 {
    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    const title = try std.fmt.allocPrint(arena, "{s} #{s}", .{ if (section == .issues) "Issue" else "Review", item.id });
    try html.pageStart(w, title, site.repository, section);
    try body(w, arena, site, item);
    try html.pageEnd(w);
    return aw.written();
}

// ── pages ──────────────────────────────────────────────────────────

fn writeHome(w: *Io.Writer, arena: std.mem.Allocator, io: Io, site: Site) !void {
    try w.writeAll("<h1>Overview</h1>\n<table class=\"meta\">\n");
    try metaRow(w, "Repository", site.repository);
    if (site.base_branch.len > 0) try metaCode(w, "Base branch", site.base_branch);
    if (git.runOrFail(arena, io, &.{ "branch", "--show-current" })) |out| {
        const branch = std.mem.trim(u8, out, " \r\n");
        if (branch.len > 0) try metaCode(w, "Current branch", branch);
    } else |_| {}
    try w.writeAll("</table>\n<div class=\"stats\">\n");
    for ([_][]const u8{ "open", "blocked", "closed" }) |status| {
        var n: usize = 0;
        for (site.issues) |i| {
            if (std.mem.eql(u8, i.status, status)) n += 1;
        }
        try w.print("<a class=\"stat\" href=\"issues.html#{s}\"><b>{d}</b>{s} issues</a>\n", .{ status, n, status });
    }
    var active: usize = 0;
    for (site.reviews) |r| {
        if (!r.done) active += 1;
    }
    try w.print("<a class=\"stat\" href=\"reviews.html\"><b>{d}</b>active reviews</a>\n", .{active});
    try w.print("<a class=\"stat\" href=\"reviews.html\"><b>{d}</b>finished reviews</a>\n", .{site.reviews.len - active});
    try w.writeAll("</div>\n");

    try w.writeAll("<h2>Open and blocked issues</h2>\n");
    try issueTable(w, site.issues, &.{ "open", "blocked" });
    if (active > 0) {
        try w.writeAll("<h2>Active reviews</h2>\n");
        try reviewTable(w, site.reviews, true);
    }
}

fn writeIssueList(w: *Io.Writer, _: std.mem.Allocator, _: Io, site: Site) !void {
    try w.writeAll("<h1>Issues</h1>\n");
    for ([_][]const u8{ "open", "blocked", "closed" }) |status| {
        var n: usize = 0;
        for (site.issues) |i| {
            if (std.mem.eql(u8, i.status, status)) n += 1;
        }
        try w.print("<h2 id=\"{s}\">{c}{s} <span class=\"muted\">{d}</span></h2>\n", .{ status, std.ascii.toUpper(status[0]), status[1..], n });
        try issueTable(w, site.issues, &.{status});
    }
}

fn issueTable(w: *Io.Writer, all: []const Issue, statuses: []const []const u8) !void {
    var any = false;
    for (all) |i| {
        for (statuses) |s| {
            if (std.mem.eql(u8, i.status, s)) any = true;
        }
    }
    if (!any) return w.writeAll("<p class=\"muted\">None.</p>\n");

    try w.writeAll("<table class=\"list\">\n<tr><th>#</th><th>Title</th><th>Status</th><th>Branch</th><th>Created</th></tr>\n");
    for (all) |i| {
        const shown = for (statuses) |s| {
            if (std.mem.eql(u8, i.status, s)) break true;
        } else false;
        if (!shown) continue;
        try w.print("<tr><td><a href=\"issue-{s}.html\">#{s}</a></td><td><a href=\"issue-{s}.html\">", .{ i.id, i.id, i.id });
        try html.escaped(w, i.title);
        try w.writeAll("</a>");
        if (i.waiting.len > 0) {
            try w.writeAll(" <span class=\"muted\">(waits for ");
            try html.escaped(w, i.waiting);
            try w.writeAll(")</span>");
        }
        try w.writeAll("</td><td>");
        try html.label(w, i.status);
        try w.writeAll("</td><td>");
        const branch = issues.frontmatterField(i.content, "branch") orelse "";
        if (branch.len > 0) {
            try w.writeAll("<code>");
            try html.escaped(w, branch);
            try w.writeAll("</code>");
        }
        try w.writeAll("</td><td>");
        try html.escaped(w, issues.frontmatterField(i.content, "created") orelse "");
        try w.writeAll("</td></tr>\n");
    }
    try w.writeAll("</table>\n");
}

fn writeIssuePage(w: *Io.Writer, arena: std.mem.Allocator, site: Site, i: Issue) !void {
    try w.print("<h1><span class=\"muted\">#{s}</span> ", .{i.id});
    try html.escaped(w, i.title);
    try w.writeAll(" ");
    try html.label(w, i.status);
    try w.writeAll("</h1>\n<table class=\"meta\">\n");
    try metaRow(w, "Created", issues.frontmatterField(i.content, "created") orelse "");

    const depends = issues.frontmatterField(i.content, "depends") orelse "";
    if (depends.len > 0) {
        try w.writeAll("<tr><td>Depends on</td><td>");
        var it = std.mem.splitScalar(u8, depends, ',');
        var first = true;
        while (it.next()) |raw| {
            const id = std.mem.trim(u8, raw, " \t");
            if (id.len == 0) continue;
            if (!first) try w.writeAll(", ");
            first = false;
            try w.writeAll("<a href=\"issue-");
            try html.escaped(w, id);
            try w.writeAll(".html\">#");
            try html.escaped(w, id);
            try w.writeAll("</a>");
        }
        if (i.waiting.len > 0) {
            try w.writeAll(" <span class=\"muted\">(waits for ");
            try html.escaped(w, i.waiting);
            try w.writeAll(")</span>");
        }
        try w.writeAll("</td></tr>\n");
    }
    const branch = issues.frontmatterField(i.content, "branch") orelse "";
    if (branch.len > 0) try metaCode(w, "Branch", branch);
    const base = issues.frontmatterField(i.content, "base") orelse "";
    if (base.len > 0) try metaCode(w, "Base", base);
    try metaCode(w, "File", i.path);
    try w.writeAll("</table>\n");

    // Reviews of this issue, newest first.
    try w.writeAll("<h2>Reviews</h2>\n");
    var any = false;
    var k = site.reviews.len;
    while (k > 0) {
        k -= 1;
        const r = site.reviews[k];
        const issue = r.issue orelse continue;
        if (!std.mem.eql(u8, issue, i.id)) continue;
        if (!any) try w.writeAll("<table class=\"list\">\n<tr><th>#</th><th>State</th><th>Verdict</th><th>Findings</th><th>Files</th></tr>\n");
        any = true;
        try reviewRow(w, r, false);
    }
    try w.writeAll(if (any) "</table>\n" else "<p class=\"muted\">None yet.</p>\n");

    const split = try issues.splitAuto(arena, issueBody(i.content, i.title));
    try w.writeAll("<div class=\"box\">\n");
    try html.markdown(w, split.text);
    try w.writeAll("</div>\n");
    if (split.files.len > 0) {
        try w.print("<details class=\"box\"><summary>Files edited by Claude Code <span class=\"muted\">({d}, recorded automatically)</span></summary>\n<ul>\n", .{split.files.len});
        for (split.files) |f| {
            try w.writeAll("<li><code>");
            try html.escaped(w, f);
            try w.writeAll("</code></li>\n");
        }
        try w.writeAll("</ul>\n</details>\n");
    } else if (split.sections > 0) {
        try w.print("<p class=\"muted\">Edit records by Claude Code: {d} (without file names)</p>\n", .{split.sections});
    }
}

/// The issue text after the frontmatter and the "# Title" line.
fn issueBody(content: []const u8, title: []const u8) []const u8 {
    var body = content;
    if (std.mem.startsWith(u8, body, "---\n")) {
        if (std.mem.find(u8, body[4..], "\n---\n")) |end| body = body[4 + end + 5 ..];
    }
    body = std.mem.trimStart(u8, body, "\r\n");
    if (std.mem.startsWith(u8, body, "# ")) {
        const end = std.mem.findScalar(u8, body, '\n') orelse body.len;
        if (std.mem.eql(u8, std.mem.trim(u8, body[2..end], " \t\r"), title)) body = body[end..];
    }
    return body;
}

test issueBody {
    try std.testing.expectEqualStrings("\n\n## Description\n\nx\n", issueBody("---\nid: 001\ntitle: T\n---\n\n# T\n\n## Description\n\nx\n", "T"));
}

fn writeReviewList(w: *Io.Writer, _: std.mem.Allocator, _: Io, site: Site) !void {
    try w.writeAll("<h1>Reviews</h1>\n");
    if (site.reviews.len == 0) return w.writeAll("<p class=\"muted\">None.</p>\n");
    try reviewTable(w, site.reviews, false);
}

fn reviewTable(w: *Io.Writer, all: []const view.Review, active_only: bool) !void {
    try w.writeAll("<table class=\"list\">\n<tr><th>#</th><th>Issue</th><th>State</th><th>Verdict</th><th>Findings</th><th>Files</th></tr>\n");
    var i = all.len;
    while (i > 0) {
        i -= 1;
        const r = all[i];
        if (active_only and r.done) continue;
        try reviewRow(w, r, true);
    }
    try w.writeAll("</table>\n");
}

fn reviewRow(w: *Io.Writer, r: view.Review, with_issue: bool) !void {
    try w.print("<tr><td><a href=\"review-{s}.html\">#{s}</a></td>", .{ r.id, r.id });
    if (with_issue) {
        try w.writeAll("<td>");
        if (r.issue) |id| try w.print("<a href=\"issue-{s}.html\">#{s}</a>", .{ id, id });
        try w.writeAll("</td>");
    }
    try w.writeAll("<td>");
    try html.label(w, if (r.done) "done" else "active");
    try w.writeAll("</td><td>");
    if (r.verdict) |v| try html.label(w, v);
    try w.print("</td><td>{d}</td><td>{d}</td></tr>\n", .{ r.findings.len, r.files.len });
}

fn writeReviewPage(w: *Io.Writer, _: std.mem.Allocator, site: Site, r: view.Review) !void {
    const title: ?[]const u8 = if (r.issue) |id| for (site.issues) |i| {
        if (std.mem.eql(u8, i.id, id)) break i.title;
    } else null else null;
    try view.writeHtml(w, r, title);
}

fn metaRow(w: *Io.Writer, name: []const u8, value: []const u8) !void {
    try w.print("<tr><td>{s}</td><td>", .{name});
    try html.escaped(w, value);
    try w.writeAll("</td></tr>\n");
}

fn metaCode(w: *Io.Writer, name: []const u8, value: []const u8) !void {
    try w.print("<tr><td>{s}</td><td><code>", .{name});
    try html.escaped(w, value);
    try w.writeAll("</code></td></tr>\n");
}
