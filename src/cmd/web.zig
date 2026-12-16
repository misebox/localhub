//! The pages `lh serve` shows: built from .localhub/ on every request, so
//! they are always current. `--web` on other commands opens one of them in
//! the running server.

const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const commits = @import("../lib/commits.zig");
const config_mod = @import("../lib/config.zig");
const diff = @import("../lib/diff.zig");
const diff_html = @import("../lib/diff_html.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const history = @import("../lib/history.zig");
const html = @import("../lib/html.zig");
const ids = @import("../lib/ids.zig");
const issues = @import("../lib/issues.zig");
const refs = @import("../lib/refs.zig");
const paths = @import("../lib/paths.zig");
const date = @import("../lib/date.zig");
const issue_cmd = @import("issue.zig");
const view = @import("review_view.zig");

const lh = paths.localhub_dir;
/// "<port> <token> <auth|open>\n" of the last `lh serve`. The token is
/// kept, so the browser's cookie stays good after a restart on the same port.
pub const state_path = lh ++ "/tmp/serve";
const active_dir = lh ++ "/reviews/active";
const done_dir = lh ++ "/reviews/done";

pub const Target = union(enum) {
    home,
    /// The status shown: open, blocked, closed or all.
    issues: []const u8,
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

pub const State = struct {
    port: u16,
    token: []const u8,
    /// False with `lh serve --no-auth`: no token is asked for.
    auth: bool,

    /// The cookie that carries the token. Browsers share cookies between
    /// the ports of a host, so its name holds the port.
    pub fn cookieName(self: State, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "lh_{d}", .{self.port}) catch unreachable; // "lh_65535" fits
    }

    /// The URL that opens `path` ("/issues/3"): through /auth/<token>,
    /// which sets the cookie, unless the server asks for no token.
    pub fn url(self: State, arena: std.mem.Allocator, path: []const u8) ![]const u8 {
        if (!self.auth) return std.fmt.allocPrint(arena, "http://127.0.0.1:{d}{s}", .{ self.port, path });
        if (std.mem.eql(u8, path, "/")) return std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/auth/{s}", .{ self.port, self.token });
        var aw: Io.Writer.Allocating = .init(arena);
        try aw.writer.print("http://127.0.0.1:{d}/auth/{s}?next=", .{ self.port, self.token });
        try refs.writeEncoded(&aw.writer, path);
        return aw.written();
    }
};

/// The value a form that changes something must send back: made from the
/// token, so only pages of this server have it. Even with `--no-auth`
/// another site cannot read it.
pub fn csrfToken(buf: *[64]u8, token: []const u8) []const u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update(token);
    h.update("|lh-form");
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return std.fmt.bufPrint(buf, "{x}", .{&digest}) catch unreachable; // 64 hex digits fit
}

/// The last `lh serve`'s port, token and mode, or null.
pub fn readState(arena: std.mem.Allocator, io: Io) !?State {
    const text = try files.readOptional(io, arena, state_path, 256) orelse return null;
    var it = std.mem.tokenizeAny(u8, text, " \n");
    const port = std.fmt.parseInt(u16, it.next() orelse return null, 10) catch return null;
    const token = it.next() orelse return null;
    if (token.len == 0) return null;
    return .{ .port = port, .token = token, .auth = !std.mem.eql(u8, it.next() orelse "auth", "open") };
}

/// "/", "/issues?status=open", "/issues/3", "/reviews?state=all", "/reviews/2".
pub fn pagePath(arena: std.mem.Allocator, target: Target) ![]const u8 {
    return switch (target) {
        .home => "/",
        .issues => |status| try std.fmt.allocPrint(arena, "/issues?status={s}", .{status}),
        .reviews => "/reviews?state=all",
        .issue => |id| try std.fmt.allocPrint(arena, "/issues/{d}", .{idNumber(id)}),
        .review => |id| try std.fmt.allocPrint(arena, "/reviews/{d}", .{idNumber(id)}),
    };
}

/// Open the `target` page in the running `lh serve`, or print its URL with `no_open`.
pub fn open(gpa: std.mem.Allocator, io: Io, target: Target, no_open: bool) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const state = try readState(arena, io) orelse
        cli.fail(io, "lh serve is not running; start it in another terminal with `lh serve`", .{});
    if (!isServing(io, state)) {
        cli.fail(io, "lh serve is not running; start it in another terminal with `lh serve`", .{});
    }
    const url = try state.url(arena, try pagePath(arena, target));
    try cli.print(io, "{s}\n", .{url});
    if (no_open) return;
    if (!html.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});
}

/// Whether this project's `lh serve` answers on the state's port. Only
/// this project's server accepts its token.
pub fn isServing(io: Io, state: State) bool {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(state.port) };
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    defer stream.close(io);
    var wbuf: [512]u8 = undefined;
    var sw = stream.writer(io, &wbuf);
    var name_buf: [16]u8 = undefined;
    sw.interface.print("GET /_state HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nCookie: {s}={s}\r\nConnection: close\r\n\r\n", .{ state.port, state.cookieName(&name_buf), state.token }) catch return false;
    sw.interface.flush() catch return false;
    var rbuf: [256]u8 = undefined;
    var sr = stream.reader(io, &rbuf);
    const line = sr.interface.takeDelimiterExclusive('\n') catch return false;
    return std.mem.startsWith(u8, line, "HTTP/1.1 200") or std.mem.startsWith(u8, line, "HTTP/1.0 200");
}

/// The page at `path` ("/", "/issues/3", "/blob/main/a.zig", ...), or null
/// if there is none. Built from .localhub/ now. `query`: after "?", for
/// the lists.
pub fn render(arena: std.mem.Allocator, io: Io, path: []const u8, query: []const u8, csrf: []const u8) !?[]const u8 {
    // Freed with the arena.
    const cfg = try config_mod.read(arena, io, config_mod.path);
    if (std.mem.startsWith(u8, path, "/blob/")) return renderBlob(arena, io, cfg.repository_name, path["/blob/".len..]);
    if (std.mem.startsWith(u8, path, "/tree/")) return renderTree(arena, io, cfg.repository_name, std.mem.trimEnd(u8, path["/tree/".len..], "/"));
    if (std.mem.startsWith(u8, path, "/commits/")) return renderCommits(arena, io, cfg, std.mem.trimEnd(u8, path["/commits/".len..], "/"), query);
    if (std.mem.startsWith(u8, path, "/commit/")) return renderCommit(arena, io, cfg.repository_name, std.mem.trimEnd(u8, path["/commit/".len..], "/"));
    const site: Site = .{
        .io = io,
        .repository = cfg.repository_name,
        .base_branch = cfg.base_branch,
        .base = try issues.defaultBase(arena, io, cfg.base_branch),
        .issues = try loadIssues(arena, io),
        .reviews = try view.loadAll(arena, io),
        .query = query,
        .csrf = csrf,
    };

    // "/issues/" is "/issues".
    const p = if (path.len > 1) std.mem.trimEnd(u8, path, "/") else path;
    if (std.mem.eql(u8, p, "/")) return try page(arena, io, "Overview", site, .home, writeHome);
    if (std.mem.eql(u8, p, "/issues")) return try page(arena, io, "Issues", site, .issues, writeIssueList);
    if (std.mem.eql(u8, p, "/reviews")) return try page(arena, io, "Reviews", site, .reviews, writeReviewList);
    if (idIn(p, "/issues/")) |n| {
        for (site.issues) |i| {
            if (idNumber(i.id) == n) return try one(arena, site, .issues, i, writeIssuePage);
        }
    }
    if (idIn(p, "/reviews/")) |n| {
        for (site.reviews) |r| {
            if (idNumber(r.id) == n) return try one(arena, site, .reviews, r, writeReviewPage);
        }
    }
    // "/reviews/2/files": every file of the branch the review saw.
    if (std.mem.endsWith(u8, p, "/files")) {
        if (idIn(p[0 .. p.len - "/files".len], "/reviews/")) |n| {
            for (site.reviews) |r| {
                if (idNumber(r.id) == n) return try one(arena, site, .reviews, r, writeReviewFiles);
            }
        }
    }
    return null;
}

/// The files of the commit the review saw (else of its branch), as a tree;
/// those in the review are marked and link to their diff.
fn writeReviewFiles(w: *Io.Writer, arena: std.mem.Allocator, site: Site, r: view.Review) !void {
    const n = idNumber(r.id);
    try w.print("<h1><a href=\"/reviews/{d}\">Review #{s}</a> &middot; all files</h1>\n", .{ n, r.id });
    const commit = r.head orelse r.branch orelse
        return w.writeAll("<p class=\"muted\">This review does not record its branch.</p>\n");
    const out = git.runOrFail(arena, site.io, &.{ "ls-tree", "-r", "-z", "--name-only", commit }) catch
        return w.writeAll("<p class=\"muted\">The commit is no longer in the repository.</p>\n");

    var list: std.ArrayList(html.TreeFile) = .empty;
    const reviewed = try arena.alloc(bool, r.files.len);
    @memset(reviewed, false);
    var it = std.mem.splitScalar(u8, out, 0);
    while (it.next()) |path| {
        if (path.len == 0) continue;
        var item: html.TreeFile = .{ .path = path, .href = "" };
        for (r.files, 0..) |f, fi| {
            if (!std.mem.eql(u8, f.path, path)) continue;
            reviewed[fi] = true;
            item.change = @tagName(f.status);
            item.href = try std.fmt.allocPrint(arena, "/reviews/{d}#f{d}", .{ n, fi });
        }
        if (item.href.len == 0) {
            var aw: Io.Writer.Allocating = .init(arena);
            try refs.writeBlobHref(&aw.writer, commit, path, 0, 0);
            item.href = aw.written();
        }
        try list.append(arena, item);
    }
    // Files the review saw that the commit lacks: deleted, or not committed.
    for (r.files, reviewed, 0..) |f, seen, fi| {
        if (seen) continue;
        try list.append(arena, .{ .path = f.path, .href = try std.fmt.allocPrint(arena, "/reviews/{d}#f{d}", .{ n, fi }), .change = @tagName(f.status) });
    }

    try w.writeAll("<p class=\"muted\">");
    if (r.branch) |b| {
        try html.branchLink(w, b);
        try w.writeAll(" ");
    }
    try w.print("at {s} &middot; {d} files, {d} in the review</p>\n", .{ commit[0..@min(commit.len, 10)], list.items.len, r.files.len });
    try html.writeFileTree(arena, w, list.items, false);
}

/// "/issues/3" -> 3 for prefix "/issues/".
fn idIn(path: []const u8, prefix: []const u8) ?u32 {
    if (!std.mem.startsWith(u8, path, prefix)) return null;
    const id = path[prefix.len..];
    if (id.len == 0) return null;
    for (id) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, id, 10) catch null;
}

/// A value that changes when an issue, review or the config changes: the
/// pages poll it and reload. Caller owns nothing; uses `arena`.
pub fn fingerprint(arena: std.mem.Allocator, io: Io) ![]const u8 {
    var h = std.hash.Wyhash.init(0);
    for ([_][]const u8{ issues.open_dir, issues.blocked_dir, issues.closed_dir, history.dir, active_dir, done_dir }) |dir_path| {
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
    io: Io,
    repository: []const u8,
    base_branch: []const u8,
    /// base_branch, else main or master if there is one.
    base: ?[]const u8,
    issues: []const Issue,
    reviews: []const view.Review,
    /// The request's query, after "?".
    query: []const u8,
    /// Goes into forms that change something; see `csrfToken`.
    csrf: []const u8,

    fn issue(self: Site, id: []const u8) ?Issue {
        for (self.issues) |i| {
            if (std.mem.eql(u8, i.id, id)) return i;
        }
        return null;
    }

    /// The issue's branch, else the base branch.
    fn issueBranch(self: Site, i: Issue) ?[]const u8 {
        const b = issues.frontmatterField(i.content, "branch") orelse "";
        return if (b.len > 0) b else self.base;
    }

    /// The branch the review reviewed, else its issue's, else the base branch.
    fn reviewBranch(self: Site, r: view.Review) ?[]const u8 {
        if (r.branch) |b| return b;
        if (r.issues.len > 0) {
            if (self.issue(r.issues[0])) |i| return self.issueBranch(i);
        }
        return self.base;
    }

    fn context(self: *const Site, branch: ?[]const u8) refs.Context {
        return .{ .branch = branch, .lookup = self, .branchOf = branchOf };
    }

    fn branchOf(lookup: *const anyopaque, kind: refs.Kind, id: []const u8) ?[]const u8 {
        const self: *const Site = @ptrCast(@alignCast(lookup));
        switch (kind) {
            .issue => if (self.issue(id)) |i| return self.issueBranch(i),
            .review => for (self.reviews) |r| {
                if (std.mem.eql(u8, r.id, id)) return self.reviewBranch(r);
            },
        }
        return null;
    }
};

const Issue = struct {
    id: []const u8,
    title: []const u8,
    status: []const u8,
    path: []const u8,
    content: []const u8,
    /// "#003, #005": dependencies that are not closed. Empty when closed.
    waiting: []const u8,
    /// When its file or its log last changed, in seconds since the epoch.
    updated: i64,
};

/// When `path` last changed, or 0 if it is missing.
fn modified(io: Io, path: []const u8) i64 {
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch return 0;
    return st.mtime.toSeconds();
}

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
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir_path, name });
            const log = try std.fmt.allocPrint(arena, "{s}/{s}.log", .{ history.dir, name[0..dash] });
            try list.append(arena, .{
                .id = name[0..dash],
                .title = issues.frontmatterField(content, "title") orelse name[dash + 1 .. name.len - 3],
                .status = status,
                .path = path,
                .content = content,
                .waiting = if (closed) "" else try issue_cmd.waitingFor(arena, io, content),
                .updated = @max(modified(io, path), modified(io, log)),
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
    try w.writeAll("<h1>Overview</h1>\n<dl class=\"meta\">\n");
    try metaRow(w, "Repository", site.repository);
    if (site.base_branch.len > 0) try metaBranch(w, "Base branch", site.base_branch);
    if (git.runOrFail(arena, io, &.{ "branch", "--show-current" })) |out| {
        const branch = std.mem.trim(u8, out, " \r\n");
        if (branch.len > 0) try metaBranch(w, "Current branch", branch);
    } else |_| {}
    try w.writeAll("</dl>\n<div class=\"stats\">\n");
    for ([_][]const u8{ "open", "blocked", "closed" }) |status| {
        var n: usize = 0;
        for (site.issues) |i| {
            if (std.mem.eql(u8, i.status, status)) n += 1;
        }
        try w.print("<a class=\"stat s-{s}\" href=\"/issues?status={s}\"><b>{d}</b>{s} issues</a>\n", .{ status, status, n, status });
    }
    var active: usize = 0;
    for (site.reviews) |r| {
        if (!r.done) active += 1;
    }
    try w.print("<a class=\"stat s-active\" href=\"/reviews?state=active\"><b>{d}</b>active reviews</a>\n", .{active});
    try w.print("<a class=\"stat s-done\" href=\"/reviews?state=done\"><b>{d}</b>finished reviews</a>\n", .{site.reviews.len - active});
    try w.writeAll("</div>\n");

    try w.writeAll("<h2>Open and blocked issues</h2>\n");
    try issueTable(w, arena, io, site.issues, &.{ "open", "blocked" }, null);
    if (active > 0) {
        try w.writeAll("<h2>Active reviews</h2>\n");
        try reviewTable(w, arena, site, try newestFirst(view.Review, arena, site.reviews), true, null);
    }
}

// ── list pages: filters and pages, all in the query ────────────────

const issue_statuses = [_][]const u8{ "open", "blocked", "closed", "all" };
const review_states = [_][]const u8{ "active", "done", "merged", "all" };
const review_verdicts = [_][]const u8{ "", "approve", "request-changes", "cancelled", "none" };

/// A column of a list. `key` is its name in the query.
const Column = struct {
    key: []const u8,
    name: []const u8,
    /// The first click on its heading sorts the largest or latest first.
    desc: bool = false,
};

const issue_columns = [_]Column{
    .{ .key = "id", .name = "#", .desc = true },
    .{ .key = "title", .name = "Title" },
    .{ .key = "status", .name = "Status" },
    .{ .key = "branch", .name = "Branch" },
    .{ .key = "created", .name = "Created", .desc = true },
    .{ .key = "updated", .name = "Last updated", .desc = true },
};

const review_columns = [_]Column{
    .{ .key = "id", .name = "#", .desc = true },
    .{ .key = "issue", .name = "Issue", .desc = true },
    .{ .key = "state", .name = "State" },
    .{ .key = "verdict", .name = "Verdict" },
    .{ .key = "findings", .name = "Findings", .desc = true },
    .{ .key = "files", .name = "Files", .desc = true },
    .{ .key = "updated", .name = "Last updated", .desc = true },
};

const per_page_default = 25;

/// What /issues and /reviews show, read from and written to the query:
/// /issues?status=open&q=login&sort=updated&dir=desc&page=2
/// /reviews?state=done&verdict=approve&issue=3
pub const ListQuery = struct {
    /// "/issues" or "/reviews".
    path: []const u8,
    /// "status" (issues) or "state" (reviews), and its value.
    state_key: []const u8,
    state: []const u8,
    /// Issues: text in the title.
    q: []const u8 = "",
    /// Reviews: the verdict ("none": no verdict yet); "" for any.
    verdict: []const u8 = "",
    /// Reviews: the issue they belong to ("3"); "" for any.
    issue: []const u8 = "",
    /// The key of the column it is sorted by.
    sort: []const u8 = "id",
    desc: bool = true,
    page: usize = 1,
    per_page: usize = per_page_default,

    fn columns(self: ListQuery) []const Column {
        return if (std.mem.eql(u8, self.path, "/reviews")) &review_columns else &issue_columns;
    }

    fn defaultOrder(self: ListQuery) bool {
        return std.mem.eql(u8, self.sort, "id") and self.desc;
    }

    /// A link to this list with `state` or `page` changed; a new state starts at page 1.
    fn writeHref(self: ListQuery, w: *Io.Writer, change: struct { state: ?[]const u8 = null, page: ?usize = null }) !void {
        try w.print("{s}?{s}=", .{ self.path, self.state_key });
        try refs.writeEncoded(w, change.state orelse self.state);
        for ([_]struct { []const u8, []const u8 }{ .{ "q", self.q }, .{ "verdict", self.verdict }, .{ "issue", self.issue } }) |kv| {
            if (kv[1].len == 0) continue;
            try w.print("&amp;{s}=", .{kv[0]});
            try refs.writeEncoded(w, kv[1]);
        }
        if (!self.defaultOrder()) try w.print("&amp;sort={s}&amp;dir={s}", .{ self.sort, if (self.desc) "desc" else "asc" });
        if (self.per_page != per_page_default) try w.print("&amp;per_page={d}", .{self.per_page});
        const p = if (change.state != null) 1 else change.page orelse self.page;
        if (p > 1) try w.print("&amp;page={d}", .{p});
    }
};

/// The list query in `query` ("status=open&page=2"); unknown values fall
/// back to the defaults.
pub fn listQuery(arena: std.mem.Allocator, path: []const u8, query: []const u8) !ListQuery {
    const reviews = std.mem.eql(u8, path, "/reviews");
    var lq: ListQuery = .{
        .path = path,
        .state_key = if (reviews) "state" else "status",
        .state = try choice(arena, query, if (reviews) "state" else "status", if (reviews) &review_states else &issue_statuses),
        .page = number(try param(arena, query, "page"), 1, std.math.maxInt(u32)),
        .per_page = number(try param(arena, query, "per_page"), per_page_default, 100),
    };
    const sort = try param(arena, query, "sort") orelse "";
    const dir = try param(arena, query, "dir") orelse "";
    for (lq.columns()) |c| {
        if (!std.mem.eql(u8, c.key, sort)) continue;
        lq.sort = c.key;
        lq.desc = if (std.mem.eql(u8, dir, "asc")) false else std.mem.eql(u8, dir, "desc") or c.desc;
    }
    if (reviews) {
        lq.verdict = try choice(arena, query, "verdict", &review_verdicts);
        const issue = try param(arena, query, "issue") orelse "";
        lq.issue = if (idValid(issue)) issue else "";
    } else {
        lq.q = std.mem.trim(u8, try param(arena, query, "q") orelse "", " ");
    }
    return lq;
}

/// "3" or "#003".
fn idValid(s: []const u8) bool {
    const digits = if (std.mem.startsWith(u8, s, "#")) s[1..] else s;
    if (digits.len == 0 or digits.len > 9) return false;
    for (digits) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// The value of `key` in "a=1&key=x+y", decoded: "x y". Null if it is
/// missing or malformed.
fn param(arena: std.mem.Allocator, query: []const u8, key: []const u8) !?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        const eq = std.mem.findScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..eq], key)) continue;
        const raw = try arena.dupe(u8, pair[eq + 1 ..]);
        std.mem.replaceScalar(u8, raw, '+', ' ');
        return try refs.decode(arena, raw);
    }
    return null;
}

/// `key`'s value if it is one of `allowed`, else the first of them.
fn choice(arena: std.mem.Allocator, query: []const u8, key: []const u8, allowed: []const []const u8) ![]const u8 {
    const v = try param(arena, query, key) orelse return allowed[0];
    for (allowed) |a| {
        if (std.mem.eql(u8, a, v)) return a;
    }
    return allowed[0];
}

/// A number from 1 to `max`, else `default`.
fn number(value: ?[]const u8, default: usize, max: usize) usize {
    const n = std.fmt.parseInt(usize, value orelse return default, 10) catch return default;
    return if (n >= 1 and n <= max) n else default;
}

/// The links between states, each with how many items it has.
/// The state tabs, then the filters, on one line.
fn writeListBar(w: *Io.Writer, lq: ListQuery, states: []const []const u8, counts: []const usize) !void {
    try w.writeAll("<div class=\"listbar\">");
    try writeTabs(w, lq, states, counts);
    try writeFilterForm(w, lq);
    try w.writeAll("</div>\n");
}

fn writeTabs(w: *Io.Writer, lq: ListQuery, states: []const []const u8, counts: []const usize) !void {
    try w.writeAll("<nav class=\"tabs\">");
    for (states, counts) |s, n| {
        try w.print("<a class=\"tab{s}\" href=\"", .{if (std.mem.eql(u8, s, lq.state)) " on" else ""});
        try lq.writeHref(w, .{ .state = s });
        try w.print("\">{c}{s} <span class=\"muted\">{d}</span></a>", .{ std.ascii.toUpper(s[0]), s[1..], n });
    }
    try w.writeAll("</nav>\n");
}

/// The filter form: changing it starts at page 1.
fn writeFilterForm(w: *Io.Writer, lq: ListQuery) !void {
    try w.print("<form class=\"filters\" method=\"get\" action=\"{s}\">", .{lq.path});
    try w.print("<input type=\"hidden\" name=\"{s}\" value=\"", .{lq.state_key});
    try html.escaped(w, lq.state);
    try w.writeAll("\">");
    if (std.mem.eql(u8, lq.state_key, "status")) {
        try w.writeAll("<input type=\"search\" name=\"q\" placeholder=\"Title contains\" value=\"");
        try html.escaped(w, lq.q);
        try w.writeAll("\">");
    } else {
        try w.writeAll("<select name=\"verdict\">");
        for (review_verdicts) |v| {
            try w.print("<option value=\"{s}\"{s}>{s}</option>", .{ v, if (std.mem.eql(u8, v, lq.verdict)) " selected" else "", if (v.len == 0) "any verdict" else v });
        }
        try w.writeAll("</select><input type=\"text\" name=\"issue\" placeholder=\"Issue #\" size=\"6\" value=\"");
        try html.escaped(w, lq.issue);
        try w.writeAll("\">");
    }
    if (!lq.defaultOrder()) try w.print("<input type=\"hidden\" name=\"sort\" value=\"{s}\"><input type=\"hidden\" name=\"dir\" value=\"{s}\">", .{ lq.sort, if (lq.desc) "desc" else "asc" });
    if (lq.per_page != per_page_default) try w.print("<input type=\"hidden\" name=\"per_page\" value=\"{d}\">", .{lq.per_page});
    try w.writeAll("<button type=\"submit\">Filter</button></form>\n");
}

/// The part of `total` items on the page, after clamping the page to the last.
const Slice = struct { start: usize, end: usize, page: usize, pages: usize };

fn slice(lq: ListQuery, total: usize) Slice {
    const pages = @max(1, (total + lq.per_page - 1) / lq.per_page);
    const p = @min(lq.page, pages);
    const start = (p - 1) * lq.per_page;
    return .{ .start = start, .end = @min(total, start + lq.per_page), .page = p, .pages = pages };
}

fn writePager(w: *Io.Writer, lq: ListQuery, s: Slice, total: usize, noun: []const u8) !void {
    try w.writeAll("<nav class=\"pager\">");
    if (s.page > 1) {
        try w.writeAll("<a href=\"");
        try lq.writeHref(w, .{ .page = s.page - 1 });
        try w.writeAll("\">&larr; Previous</a>");
    }
    try w.print("<span class=\"muted\">Page {d} of {d} &middot; {d} {s}</span>", .{ s.page, s.pages, total, noun });
    if (s.page < s.pages) {
        try w.writeAll("<a href=\"");
        try lq.writeHref(w, .{ .page = s.page + 1 });
        try w.writeAll("\">Next &rarr;</a>");
    }
    try w.writeAll("</nav>\n");
}

/// Whether `haystack` contains `needle`, ignoring ASCII case.
fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// The table's headings. With `lq`, each sorts the list by its column; the
/// column it is sorted by turns the order round.
fn writeHeadings(w: *Io.Writer, columns: []const Column, lq: ?ListQuery) !void {
    try w.writeAll("<table class=\"list\">\n<tr>");
    for (columns) |c| {
        const q = lq orelse {
            try w.print("<th>{s}</th>", .{c.name});
            continue;
        };
        const on = std.mem.eql(u8, q.sort, c.key);
        try w.print("<th{s}><a href=\"", .{if (!on) "" else if (q.desc) " aria-sort=\"descending\"" else " aria-sort=\"ascending\""});
        var to = q;
        to.sort = c.key;
        to.desc = if (on) !q.desc else c.desc;
        try to.writeHref(w, .{ .page = 1 });
        try w.print("\">{s}</a></th>", .{c.name});
    }
    try w.writeAll("</tr>\n");
}

/// What a column sorts by.
const SortKey = union(enum) {
    text: []const u8,
    number: i64,

    /// Whether `a` goes before `b`. Empty texts go last in both directions.
    fn before(a: SortKey, b: SortKey, desc: bool) bool {
        const order = switch (a) {
            .number => |n| std.math.order(n, b.number),
            .text => |t| order: {
                if ((t.len == 0) != (b.text.len == 0)) return b.text.len == 0;
                break :order std.ascii.orderIgnoreCase(t, b.text);
            },
        };
        return order == if (desc) std.math.Order.gt else std.math.Order.lt;
    }
};

fn issueKey(i: Issue, column: []const u8) SortKey {
    if (std.mem.eql(u8, column, "id")) return .{ .number = idNumber(i.id) };
    if (std.mem.eql(u8, column, "updated")) return .{ .number = i.updated };
    if (std.mem.eql(u8, column, "title")) return .{ .text = i.title };
    if (std.mem.eql(u8, column, "status")) return .{ .text = i.status };
    return .{ .text = issues.frontmatterField(i.content, column) orelse "" }; // branch, created
}

fn reviewKey(r: view.Review, column: []const u8) SortKey {
    if (std.mem.eql(u8, column, "id")) return .{ .number = idNumber(r.id) };
    if (std.mem.eql(u8, column, "updated")) return .{ .number = r.updated };
    if (std.mem.eql(u8, column, "issue")) return .{ .number = if (r.issues.len > 0) idNumber(r.issues[0]) else 0 };
    if (std.mem.eql(u8, column, "findings")) return .{ .number = @intCast(r.findings.len) };
    if (std.mem.eql(u8, column, "files")) return .{ .number = @intCast(r.files.len) };
    return .{ .text = if (std.mem.eql(u8, column, "state")) stateWord(r) else r.verdict orelse "" };
}

/// `all`, which is oldest first, newest first.
fn newestFirst(comptime T: type, arena: std.mem.Allocator, all: []const T) ![]T {
    const out = try arena.dupe(T, all);
    std.mem.reverse(T, out);
    return out;
}

/// `all` as `lq` sorts it; equal ones newest first.
fn ordered(comptime T: type, arena: std.mem.Allocator, all: []const T, lq: ListQuery, comptime key: fn (T, []const u8) SortKey) ![]const T {
    const out = try newestFirst(T, arena, all);
    std.mem.sort(T, out, lq, struct {
        fn lt(q: ListQuery, a: T, b: T) bool {
            return key(a, q.sort).before(key(b, q.sort), q.desc);
        }
    }.lt);
    return out;
}

fn writeIssueList(w: *Io.Writer, arena: std.mem.Allocator, _: Io, site: Site) !void {
    const lq = try listQuery(arena, "/issues", site.query);
    try w.writeAll("<h1>Issues</h1>\n");

    var counts: [issue_statuses.len]usize = @splat(0);
    var shown: std.ArrayList(Issue) = .empty;
    for (try ordered(Issue, arena, site.issues, lq, issueKey)) |i| {
        if (lq.q.len > 0 and !containsIgnoreCase(i.title, lq.q)) continue;
        for (issue_statuses, &counts) |s, *n| {
            if (std.mem.eql(u8, s, "all") or std.mem.eql(u8, s, i.status)) n.* += 1;
        }
        if (std.mem.eql(u8, lq.state, "all") or std.mem.eql(u8, lq.state, i.status)) try shown.append(arena, i);
    }
    try writeListBar(w, lq, &issue_statuses, &counts);
    const s = slice(lq, shown.items.len);
    try issueTable(w, arena, site.io, shown.items[s.start..s.end], &issue_statuses, lq);
    try writePager(w, lq, s, shown.items.len, "issues");
}

/// The issues of `all` whose status is one of `statuses` ("all": any).
/// `lq`: the list it is a page of, for the headings' links.
fn issueTable(w: *Io.Writer, arena: std.mem.Allocator, io: Io, all: []const Issue, statuses: []const []const u8, lq: ?ListQuery) !void {
    const Match = struct {
        fn f(i: Issue, ss: []const []const u8) bool {
            for (ss) |s| {
                if (std.mem.eql(u8, s, "all") or std.mem.eql(u8, i.status, s)) return true;
            }
            return false;
        }
    };
    const any = for (all) |i| {
        if (Match.f(i, statuses)) break true;
    } else false;
    if (!any) return w.writeAll("<p class=\"muted\">None.</p>\n");

    try writeHeadings(w, &issue_columns, lq);
    for (all) |i| {
        const shown = Match.f(i, statuses);
        if (!shown) continue;
        try w.print("<tr class=\"r s-{s}\"><td><a href=\"/issues/{d}\">#{s}</a></td><td><a href=\"/issues/{d}\">", .{ i.status, idNumber(i.id), i.id, idNumber(i.id) });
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
        if (branch.len > 0) try html.branchLink(w, branch);
        try w.writeAll("</td><td>");
        try html.escaped(w, issues.frontmatterField(i.content, "created") orelse "");
        try w.print("</td><td>{s}</td></tr>\n", .{&date.minute(arena, io, i.updated)});
    }
    try w.writeAll("</table>\n");
}

fn writeIssuePage(w: *Io.Writer, arena: std.mem.Allocator, site: Site, i: Issue) !void {
    const created = issues.frontmatterField(i.content, "created") orelse "";
    try w.print("<div class=\"head s-{s}\"><h1><span class=\"id\">#{s}</span>", .{ i.status, i.id });
    try html.escaped(w, i.title);
    try w.writeAll("</h1>\n<p class=\"sub\">");
    try html.label(w, i.status);
    try w.writeAll("<span>Created ");
    try html.escaped(w, created);
    try w.writeAll("</span></p></div>\n<div class=\"cols\"><div>\n");

    const body = issueBody(i.content, i.title);
    const ctx = site.context(site.issueBranch(i));
    const split = try history.splitComments(arena, body);
    try w.writeAll("<div class=\"box body\">\n");
    try html.markdown(w, split.head, ctx);
    try w.writeAll("</div>\n");
    const auto = try issues.splitAuto(arena, body);
    if (auto.files.len > 0) {
        try w.print("<details class=\"box\"><summary>Files edited by Claude Code <span class=\"muted\">({d}, recorded automatically)</span></summary>\n<ul>\n", .{auto.files.len});
        for (auto.files) |f| {
            try w.writeAll("<li><code>");
            try html.escaped(w, f);
            try w.writeAll("</code></li>\n");
        }
        try w.writeAll("</ul>\n</details>\n");
    } else if (auto.sections > 0) {
        try w.print("<p class=\"muted\">Edit records by Claude Code: {d} (without file names)</p>\n", .{auto.sections});
    }

    var mine: std.ArrayList(history.ReviewRef) = .empty;
    for (site.reviews) |r| {
        if (r.has(i.id)) try mine.append(arena, .{ .id = r.id, .created = r.created });
    }
    const items = try history.timeline(arena, try history.read(arena, site.io, i.id), split.comments, issues.frontmatterField(i.content, "created"), mine.items);
    try w.writeAll("<h2>Activity</h2>\n<ul class=\"timeline\">\n");
    for (items) |item| switch (item) {
        .event => |e| {
            try w.print("<li><span class=\"when\">{s}</span>", .{&history.displayTime(e.at)});
            try history.writeEvent(w, e, true);
            try w.writeAll("</li>\n");
        },
        .comment => |c| {
            try w.print("<li id=\"c{d}\" class=\"k-comment\"><span class=\"when\">{s}</span>commented <span class=\"num\">{d}</span>\n<div class=\"box\">\n", .{ c.n, &history.displayTime(c.c.at), c.n });
            try html.markdown(w, c.c.text, ctx);
            try w.writeAll("</div></li>\n");
        },
    };
    try w.writeAll("</ul>\n");
    // `lh issue comment`, from the page.
    try w.print(
        \\<form class="composer" method="post" action="/issues/{d}/comment">
        \\<input type="hidden" name="csrf" value="{s}">
        \\<textarea name="text" required aria-label="Comment" placeholder="Comment (Markdown; issue#3, review#2 and @path:line become links)"></textarea>
        \\<div class="row"><span class="muted">Claude Code reads it with <code>lh issue show {d}</code>.</span><button type="submit" class="btn primary">Comment</button></div>
        \\</form>
        \\</div>
        \\<aside class="side"><section><h2>Details</h2><dl class="meta">
        \\
    , .{ idNumber(i.id), site.csrf, idNumber(i.id) });

    const depends = issues.frontmatterField(i.content, "depends") orelse "";
    if (depends.len > 0) {
        try w.writeAll("<dt>Depends on</dt><dd>");
        var it = std.mem.splitScalar(u8, depends, ',');
        var first = true;
        while (it.next()) |raw| {
            const id = std.mem.trim(u8, raw, " \t");
            if (id.len == 0) continue;
            if (!first) try w.writeAll(", ");
            first = false;
            try w.print("<a href=\"/issues/{d}\">#", .{idNumber(id)});
            try html.escaped(w, id);
            try w.writeAll("</a>");
        }
        if (i.waiting.len > 0) {
            try w.writeAll(" <span class=\"muted\">(waits for ");
            try html.escaped(w, i.waiting);
            try w.writeAll(")</span>");
        }
        try w.writeAll("</dd>\n");
    }
    const branch = issues.frontmatterField(i.content, "branch") orelse "";
    if (branch.len > 0) try metaBranch(w, "Branch", branch);
    const base = issues.frontmatterField(i.content, "base") orelse "";
    if (base.len > 0) try metaBranch(w, "Base", base);
    try metaCode(w, "File", i.path);
    try w.writeAll("</dl></section>\n");

    // Reviews of this issue, newest first.
    try w.writeAll("<section><h2>Reviews</h2>\n");
    var any = false;
    var k = site.reviews.len;
    while (k > 0) {
        k -= 1;
        const r = site.reviews[k];
        if (!r.has(i.id)) continue;
        if (!any) try w.writeAll("<ul class=\"mini\">\n");
        any = true;
        try w.print("<li><a href=\"/reviews/{d}\">review#{s}</a>", .{ idNumber(r.id), r.id });
        try html.label(w, stateWord(r));
        if (r.verdict) |v| try html.label(w, v);
        try w.print("<span class=\"muted\">{d} findings</span></li>\n", .{r.findings.len});
    }
    try w.writeAll(if (any) "</ul></section>\n" else "<p class=\"muted\">None yet.</p></section>\n");
    try w.writeAll("</aside></div>\n");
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

fn reviewState(r: view.Review, state: []const u8) bool {
    if (std.mem.eql(u8, state, "all")) return true;
    if (std.mem.eql(u8, state, "active")) return !r.done;
    if (std.mem.eql(u8, state, "done")) return r.done;
    return r.merged != null;
}

fn writeReviewList(w: *Io.Writer, arena: std.mem.Allocator, _: Io, site: Site) !void {
    const lq = try listQuery(arena, "/reviews", site.query);
    try w.writeAll("<h1>Reviews</h1>\n");

    var issue_buf: ids.Buf = undefined;
    const issue: ?[]const u8 = if (lq.issue.len > 0)
        ids.normalize(&issue_buf, std.mem.trimStart(u8, lq.issue, "#")) catch null
    else
        null;
    var counts: [review_states.len]usize = @splat(0);
    var shown: std.ArrayList(view.Review) = .empty;
    for (try ordered(view.Review, arena, site.reviews, lq, reviewKey)) |r| {
        if (issue) |i| if (!r.has(i)) continue;
        if (lq.verdict.len > 0) {
            const v = r.verdict orelse "none";
            if (!std.mem.eql(u8, v, lq.verdict)) continue;
        }
        for (review_states, &counts) |s, *n| {
            if (reviewState(r, s)) n.* += 1;
        }
        if (reviewState(r, lq.state)) try shown.append(arena, r);
    }
    try writeListBar(w, lq, &review_states, &counts);
    const s = slice(lq, shown.items.len);
    if (s.start == s.end) {
        try w.writeAll("<p class=\"muted\">None.</p>\n");
    } else {
        try reviewTable(w, arena, site, shown.items[s.start..s.end], false, lq);
    }
    try writePager(w, lq, s, shown.items.len, "reviews");
}

/// `list` in its order; `active_only`: only reviews without a verdict yet.
fn reviewTable(w: *Io.Writer, arena: std.mem.Allocator, site: Site, list: []const view.Review, active_only: bool, lq: ?ListQuery) !void {
    try writeHeadings(w, &review_columns, lq);
    for (list) |r| {
        if (active_only and r.done) continue;
        try reviewRow(w, arena, site, r);
    }
    try w.writeAll("</table>\n");
}

fn stateWord(r: view.Review) []const u8 {
    return if (r.merged != null) "merged" else if (r.done) "done" else "active";
}

fn reviewRow(w: *Io.Writer, arena: std.mem.Allocator, site: Site, r: view.Review) !void {
    try w.print("<tr class=\"r s-{s}\"><td><a href=\"/reviews/{d}\">#{s}</a></td><td>", .{ r.verdict orelse stateWord(r), idNumber(r.id), r.id });
    for (r.issues, 0..) |id, n| {
        if (n > 0) try w.writeAll(", ");
        try w.print("<a href=\"/issues/{d}\">#{s}", .{ idNumber(id), id });
        if (site.issue(id)) |i| {
            try w.writeAll(" ");
            try html.escaped(w, i.title);
        }
        try w.writeAll("</a>");
    }
    try w.writeAll("</td><td>");
    try html.label(w, stateWord(r));
    try w.writeAll("</td><td>");
    if (r.verdict) |v| try html.label(w, v);
    try w.print("</td><td>{d}</td><td>{d}</td><td>{s}</td></tr>\n", .{ r.findings.len, r.files.len, &date.minute(arena, site.io, r.updated) });
}

fn writeReviewPage(w: *Io.Writer, arena: std.mem.Allocator, site: Site, r: view.Review) !void {
    const titles = try arena.alloc(?[]const u8, r.issues.len);
    for (r.issues, titles) |id, *t| t.* = if (site.issue(id)) |i| i.title else null;
    try view.writeHtml(arena, site.io, w, r, try reviewCommits(arena, site.io, r), try view.earlierOpen(arena, site.reviews, r), titles, site.context(site.reviewBranch(r)), site.csrf);
}

/// The commits the review saw: those of its head that its base lacked.
/// After a merge, the base before it is the merge commit's first parent.
fn reviewCommits(arena: std.mem.Allocator, io: Io, r: view.Review) ![]const commits.Commit {
    const head = r.head orelse return &.{};
    const base = if (r.merged) |m|
        try std.fmt.allocPrint(arena, "{s}^1", .{m})
    else
        try std.fmt.allocPrint(arena, "refs/heads/{s}", .{r.base orelse return &.{}});
    return commits.log(arena, io, try std.fmt.allocPrint(arena, "{s}..{s}", .{ base, head }), 0, commits_per_page);
}

// ── commits ────────────────────────────────────────────────────────

const commits_per_page = 100;

/// "/commits/<branch>", given without "/commits/": the commits the base
/// branch lacks, then the ones it has. Null if there is no such branch.
fn renderCommits(arena: std.mem.Allocator, io: Io, cfg: config_mod.Config, encoded: []const u8, query: []const u8) !?[]const u8 {
    const at = try locate(arena, io, encoded, false) orelse return null;
    if (at.path.len > 0) return null;
    const base = try issues.defaultBase(arena, io, cfg.base_branch) orelse at.branch;
    const own = try std.fmt.allocPrint(arena, "refs/heads/{s}..{s}", .{ base, at.commit });
    const own_count = commits.count(arena, io, own);
    const total = commits.count(arena, io, at.commit);
    const number_ = number(try param(arena, query, "page"), 1, std.math.maxInt(u32));

    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try html.pageStart(w, try std.fmt.allocPrint(arena, "Commits of {s}", .{at.branch}), cfg.repository_name, null);
    try writeCrumbs(w, at);
    try writeBranchTabs(w, at, .commits);
    if (number_ == 1 and own_count > 0) {
        try w.writeAll("<h2>Not in ");
        try html.escaped(w, base);
        try w.print(" <span class=\"muted\">{d}</span></h2>\n", .{own_count});
        try commits.writeTable(arena, w, io, try commits.log(arena, io, own, 0, own_count));
    }
    const shared = total - @min(own_count, total);
    if (shared > 0) {
        if (!std.mem.eql(u8, base, at.branch)) {
            try w.writeAll("<h2>In ");
            try html.escaped(w, base);
            try w.print(" <span class=\"muted\">{d}</span></h2>\n", .{shared});
        }
        // Commits reachable from both: the history of their merge base.
        const start = if (own_count == 0) at.commit else blk: {
            const out = git.runOrFail(arena, io, &.{ "merge-base", try std.fmt.allocPrint(arena, "refs/heads/{s}", .{base}), at.commit }) catch break :blk at.commit;
            break :blk std.mem.trim(u8, out, " \r\n");
        };
        try commits.writeTable(arena, w, io, try commits.log(arena, io, start, (number_ - 1) * commits_per_page, commits_per_page));
        const pages = (shared + commits_per_page - 1) / commits_per_page;
        if (pages > 1) {
            try w.writeAll("<nav class=\"pager\">");
            if (number_ > 1) try w.print("<a href=\"?page={d}\">&larr; Newer</a>", .{number_ - 1});
            try w.print("<span>Page {d} of {d}</span>", .{ number_, pages });
            if (number_ < pages) try w.print("<a href=\"?page={d}\">Older &rarr;</a>", .{number_ + 1});
            try w.writeAll("</nav>\n");
        }
    }
    try html.pageEnd(w);
    return aw.written();
}

/// "/commit/<hash>", given without "/commit/": its message and its diff,
/// a merge's against its first parent. Null if there is no such commit.
fn renderCommit(arena: std.mem.Allocator, io: Io, repository: []const u8, hash: []const u8) !?[]const u8 {
    if (hash.len < 4 or hash.len > 64) return null;
    for (hash) |c| if (!std.ascii.isHex(c)) return null;
    const found = try commits.log(arena, io, hash, 0, 1);
    if (found.len == 0) return null;
    const c = found[0];
    const body = try git.runOrFail(arena, io, &.{ "log", "-1", "--no-show-signature", "--format=%b", c.hash });
    const patch = try git.runOrFail(arena, io, &.{
        "show",           "--no-show-signature", "--format=",     "--patch",       "-m",              "--first-parent",
        "--find-renames", "--no-color",          "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/",
        c.hash,
    });
    const changed = try diff.parse(arena, patch);

    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try html.pageStart(w, c.subject, repository, null);
    try w.writeAll("<div class=\"head\"><h1>");
    try html.escaped(w, c.subject);
    try w.writeAll("</h1>\n<p class=\"sub\"><code>");
    try w.writeAll(c.short);
    try w.writeAll("</code><span>");
    try html.escaped(w, c.author);
    try w.print("</span><span>{s}</span>", .{&date.minute(arena, io, c.time)});
    var parents = std.mem.tokenizeScalar(u8, c.parents, ' ');
    while (parents.next()) |p| try w.print("<span>parent <a href=\"/commit/{s}\">{s}</a></span>", .{ p, p[0..@min(p.len, c.short.len)] });
    try w.print("<a href=\"/tree/{s}\">All files at this commit</a></p>\n", .{c.hash});
    const text = std.mem.trim(u8, body, "\r\n ");
    if (text.len > 0) {
        try w.writeAll("<div class=\"text\">");
        try html.escaped(w, text);
        try w.writeAll("</div>\n");
    }
    try w.writeAll("</div>\n");
    if (changed.len == 0) {
        try w.writeAll("<p class=\"muted\">No files changed.</p>\n");
    } else {
        const list = try arena.alloc(html.TreeFile, changed.len);
        for (changed, list, 0..) |file, *t, fi| t.* = .{
            .path = file.path,
            .href = try std.fmt.allocPrint(arena, "#f{d}", .{fi}),
            .change = @tagName(file.status),
        };
        try w.print("<div class=\"cols files-left\"><aside class=\"side\"><section>\n<h2>Changed files <span class=\"muted\">{d}</span></h2>\n", .{changed.len});
        try html.writeFileTree(arena, w, list, true);
        try w.writeAll(view.open_target_script ++ "</section></aside><div>\n");
        try diff_html.writeFiles(w, changed);
        try w.writeAll("</div></div>\n");
    }
    try html.pageEnd(w);
    return aw.written();
}

/// Links between a branch's commits and its files.
fn writeBranchTabs(w: *Io.Writer, at: Located, on: enum { commits, files }) !void {
    try w.print("<nav class=\"tabs branch-tabs\"><a class=\"tab{s}\" href=\"/commits/", .{if (on == .commits) " on" else ""});
    try refs.writeEncoded(w, at.branch);
    try w.print("\">Commits</a><a class=\"tab{s}\" href=\"/tree/", .{if (on == .files) " on" else ""});
    try refs.writeEncoded(w, at.branch);
    try w.writeAll("\">Files</a></nav>\n");
}

// ── files ──────────────────────────────────────────────────────────

/// "<branch>/<path>" from a URL, split where the branch ends.
const Located = struct {
    branch: []const u8,
    commit: []const u8,
    /// "" for the top of the branch.
    path: []const u8,
};

/// Split the percent-encoded "<branch>/<path>". A branch name may hold
/// "/", so the longest leading part that names a commit is the branch.
/// `path_needed`: the branch alone is not enough. Null if nothing matches.
fn locate(arena: std.mem.Allocator, io: Io, encoded: []const u8, path_needed: bool) !?Located {
    const decoded = try refs.decode(arena, encoded) orelse return null;
    var segments = std.mem.splitScalar(u8, decoded, '/');
    while (segments.next()) |s| {
        if (s.len == 0 or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return null;
    }
    var cut = if (path_needed) std.mem.findScalarLast(u8, decoded, '/') orelse return null else decoded.len;
    while (true) {
        const branch = decoded[0..cut];
        if (branch[0] != '-') {
            const spec = try std.fmt.allocPrint(arena, "{s}^{{commit}}", .{branch});
            if (git.runOrFail(arena, io, &.{ "rev-parse", "--verify", "--quiet", spec })) |out| {
                const path = if (cut < decoded.len) decoded[cut + 1 ..] else "";
                return .{ .branch = branch, .commit = std.mem.trim(u8, out, " \r\n"), .path = path };
            } else |_| {}
        }
        cut = std.mem.findScalarLast(u8, decoded[0..cut], '/') orelse return null;
    }
}

/// The heading of a branch's pages: the branch, linked to its top
/// directory, and each directory of `path` linked to its listing.
fn writeCrumbs(w: *Io.Writer, at: Located) !void {
    try w.writeAll("<h1 class=\"crumbs\"><a class=\"branch\" href=\"/tree/");
    try refs.writeEncoded(w, at.branch);
    try w.writeAll("\"><code>");
    try html.escaped(w, at.branch);
    try w.writeAll("</code></a>");
    var start: usize = 0;
    while (start < at.path.len) {
        const end = std.mem.findScalarPos(u8, at.path, start, '/') orelse at.path.len;
        try w.writeAll(" / ");
        if (end < at.path.len) {
            try treeLink(w, at.branch, at.path[0..end], at.path[start..end]);
        } else {
            try html.escaped(w, at.path[start..end]);
        }
        start = end + 1;
    }
    try w.print(" <span class=\"muted\">{s}</span></h1>\n", .{at.commit[0..@min(at.commit.len, 10)]});
}

fn treeLink(w: *Io.Writer, branch: []const u8, dir: []const u8, text: []const u8) !void {
    try w.writeAll("<a href=\"/tree/");
    try refs.writeEncoded(w, branch);
    try w.writeAll("/");
    try refs.writeEncoded(w, dir);
    try w.writeAll("\">");
    try html.escaped(w, text);
    try w.writeAll("</a>");
}

/// "/tree/<branch>[/<dir>]", given without "/tree/": the directory's entries
/// as committed on the branch, directories first. Null if there is none.
fn renderTree(arena: std.mem.Allocator, io: Io, repository: []const u8, encoded: []const u8) !?[]const u8 {
    const at = try locate(arena, io, encoded, false) orelse return null;
    const object = try std.fmt.allocPrint(arena, "{s}:{s}", .{ at.commit, at.path });
    const r = try git.run(arena, io, &.{ "ls-tree", "-z", object });
    if (!r.success()) return null;

    const Entry = struct { name: []const u8, dir: bool };
    var entries: std.ArrayList(Entry) = .empty;
    var it = std.mem.splitScalar(u8, r.stdout, 0);
    while (it.next()) |line| {
        // "<mode> <type> <object>\t<name>"
        const tab = std.mem.findScalar(u8, line, '\t') orelse continue;
        var fields = std.mem.splitScalar(u8, line[0..tab], ' ');
        _ = fields.next();
        const kind = fields.next() orelse continue;
        try entries.append(arena, .{ .name = line[tab + 1 ..], .dir = std.mem.eql(u8, kind, "tree") });
    }
    std.mem.sort(Entry, entries.items, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            if (a.dir != b.dir) return a.dir;
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.lt);

    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try html.pageStart(w, if (at.path.len > 0) at.path else at.branch, repository, null);
    try writeCrumbs(w, at);
    try writeBranchTabs(w, at, .files);
    try w.writeAll("<table class=\"list tree\">\n");
    for (entries.items) |e| {
        try w.writeAll("<tr><td>");
        const child = if (at.path.len > 0) try std.fmt.allocPrint(arena, "{s}/{s}", .{ at.path, e.name }) else e.name;
        if (e.dir) {
            try treeLink(w, at.branch, child, try std.fmt.allocPrint(arena, "{s}/", .{e.name}));
        } else {
            try w.writeAll("<a href=\"");
            try refs.writeBlobHref(w, at.branch, child, 0, 0);
            try w.writeAll("\">");
            try html.escaped(w, e.name);
            try w.writeAll("</a>");
        }
        try w.writeAll("</td></tr>\n");
    }
    if (entries.items.len == 0) try w.writeAll("<tr><td class=\"muted\">Empty</td></tr>\n");
    try w.writeAll("</table>\n");
    try html.pageEnd(w);
    return aw.written();
}

/// "/blob/<branch>/<path>", given without "/blob/": the file as committed
/// on the branch (or at a commit), with numbered lines. Null if there is no such file.
fn renderBlob(arena: std.mem.Allocator, io: Io, repository: []const u8, encoded: []const u8) !?[]const u8 {
    const at = try locate(arena, io, encoded, true) orelse return null;
    const path = at.path;
    const object = try std.fmt.allocPrint(arena, "{s}:{s}", .{ at.commit, path });
    const r = try git.run(arena, io, &.{ "cat-file", "blob", object });
    if (!r.success()) return null;
    const content = r.stdout;

    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try html.pageStart(w, path, repository, null);
    try writeCrumbs(w, at);
    try w.writeAll("<div class=\"blobbar\"><button id=\"copy\" type=\"button\">Copy reference</button></div>\n");

    const binary = std.mem.findScalar(u8, content[0..@min(content.len, 8000)], 0) != null;
    if (binary) {
        try w.writeAll("<p class=\"muted\">Binary file</p>\n");
    } else {
        if (fileLang(path)) |lang| {
            try w.print("<table class=\"diff blob\" data-lang=\"{s}\">\n", .{lang});
        } else {
            try w.writeAll("<table class=\"diff blob\">\n");
        }
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, content, "\n"), '\n');
        var n: usize = 1;
        while (lines.next()) |line| : (n += 1) {
            try w.print("<tr id=\"L{d}\"><td class=\"n\"><a href=\"#L{d}\">{d}</a></td><td class=\"code\">", .{ n, n, n });
            try html.escaped(w, std.mem.trimEnd(u8, line, "\r"));
            try w.writeAll("</td></tr>\n");
        }
        try w.writeAll("</table>\n");
    }
    // The reference to copy is written as in issues: @branch:path:lines.
    try w.writeAll("<script>\n(() => {\n  const ref = \"@");
    try jsString(w, at.branch);
    try w.writeAll(":");
    try jsString(w, path);
    try w.writeAll(blob_script);
    try html.pageEnd(w);
    return aw.written();
}

/// The language the page script colors `path` as: its extension, or a
/// name such as "Makefile"; null for none or a long file. Languages shiki
/// does not know stay plain.
fn fileLang(path: []const u8) ?[]const u8 {
    const name = std.fs.path.basename(path);
    for ([_]struct { []const u8, []const u8 }{ .{ "Makefile", "makefile" }, .{ "Dockerfile", "dockerfile" }, .{ "CMakeLists.txt", "cmake" } }) |kv| {
        if (std.mem.eql(u8, name, kv[0])) return kv[1];
    }
    const dot = std.mem.findScalarLast(u8, name, '.') orelse return null;
    const ext = name[dot + 1 ..];
    if (dot == 0 or ext.len == 0 or ext.len > 10) return null;
    for (ext) |c| if (!std.ascii.isAlphanumeric(c)) return null;
    if (std.mem.eql(u8, ext, "h")) return "c";
    if (std.mem.eql(u8, ext, "txt")) return null;
    return ext;
}

/// The rest of the file page's script: select lines with clicks on their
/// numbers (shift-click for a range) and copy the reference to them.
const blob_script =
    \\";
    \\  const button = document.getElementById("copy");
    \\  let first = 0;
    \\  let last = 0;
    \\  function select() {
    \\    const m = /^#L(\d+)(?:-L(\d+))?$/.exec(location.hash);
    \\    first = m ? Number(m[1]) : 0;
    \\    last = m && m[2] ? Number(m[2]) : first;
    \\    if (last < first) [first, last] = [last, first];
    \\    document.querySelectorAll("tr.sel").forEach((tr) => tr.classList.remove("sel"));
    \\    for (let n = first; n > 0 && n <= last; n++) document.getElementById("L" + n)?.classList.add("sel");
    \\  }
    \\  document.querySelectorAll("td.n a").forEach((a) => a.addEventListener("click", (ev) => {
    \\    ev.preventDefault();
    \\    const n = Number(a.textContent);
    \\    const hash = ev.shiftKey && first > 0 ? "#L" + Math.min(first, n) + "-L" + Math.max(first, n) : "#L" + n;
    \\    history.replaceState(null, "", hash);
    \\    select();
    \\  }));
    \\  button.addEventListener("click", async () => {
    \\    const lines = first === 0 ? "" : last > first ? ":" + first + "-" + last : ":" + first;
    \\    try {
    \\      await navigator.clipboard.writeText(ref + lines);
    \\      button.textContent = "Copied " + ref + lines;
    \\    } catch (e) {
    \\      button.textContent = ref + lines;
    \\    }
    \\    setTimeout(() => { button.textContent = "Copy reference"; }, 2000);
    \\  });
    \\  addEventListener("hashchange", select);
    \\  select();
    \\  if (first > 0) document.getElementById("L" + first)?.scrollIntoView({ block: "center" });
    \\})();
    \\</script>
    \\
;

/// `s` inside a double-quoted JavaScript string in a <script> element.
fn jsString(w: *Io.Writer, s: []const u8) !void {
    for (s) |c| switch (c) {
        '"', '\\' => try w.print("\\{c}", .{c}),
        '<' => try w.writeAll("\\u003c"),
        else => if (c < 0x20) try w.print("\\u{x:0>4}", .{c}) else try w.writeByte(c),
    };
}

fn metaRow(w: *Io.Writer, name: []const u8, value: []const u8) !void {
    try w.print("<dt>{s}</dt><dd>", .{name});
    try html.escaped(w, value);
    try w.writeAll("</dd>\n");
}

fn metaBranch(w: *Io.Writer, name: []const u8, branch: []const u8) !void {
    try w.print("<dt>{s}</dt><dd>", .{name});
    try html.branchLink(w, branch);
    try w.writeAll("</dd>\n");
}

fn metaCode(w: *Io.Writer, name: []const u8, value: []const u8) !void {
    try w.print("<dt>{s}</dt><dd><code>", .{name});
    try html.escaped(w, value);
    try w.writeAll("</code></dd>\n");
}

test listQuery {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const lq = try listQuery(arena, "/issues", "status=closed&q=log+in%21&sort=updated&dir=asc&page=3&per_page=10");
    try std.testing.expectEqualStrings("closed", lq.state);
    try std.testing.expectEqualStrings("log in!", lq.q);
    try std.testing.expectEqualStrings("updated", lq.sort);
    try std.testing.expect(!lq.desc);
    try std.testing.expect(!(try listQuery(arena, "/issues", "sort=title")).desc);
    try std.testing.expect((try listQuery(arena, "/issues", "sort=files")).defaultOrder());
    try std.testing.expectEqual(@as(usize, 3), lq.page);
    try std.testing.expectEqual(@as(usize, 10), lq.per_page);

    var aw: Io.Writer.Allocating = .init(arena);
    try lq.writeHref(&aw.writer, .{ .page = 4 });
    try std.testing.expectEqualStrings("/issues?status=closed&amp;q=log%20in%21&amp;sort=updated&amp;dir=asc&amp;per_page=10&amp;page=4", aw.written());
    aw.clearRetainingCapacity();
    try lq.writeHref(&aw.writer, .{ .state = "all" });
    try std.testing.expectEqualStrings("/issues?status=all&amp;q=log%20in%21&amp;sort=updated&amp;dir=asc&amp;per_page=10", aw.written());

    // Unknown values fall back to the defaults.
    const bad = try listQuery(arena, "/reviews", "state=x&verdict=maybe&issue=3a&page=0&per_page=1000&q=x");
    try std.testing.expectEqualStrings("active", bad.state);
    try std.testing.expectEqualStrings("", bad.verdict);
    try std.testing.expectEqualStrings("", bad.issue);
    try std.testing.expectEqualStrings("", bad.q);
    try std.testing.expectEqual(@as(usize, 1), bad.page);
    try std.testing.expectEqual(@as(usize, per_page_default), bad.per_page);
}

test SortKey {
    const text = struct {
        fn f(s: []const u8) SortKey {
            return .{ .text = s };
        }
    }.f;
    try std.testing.expect(text("Apple").before(text("banana"), false));
    try std.testing.expect(text("banana").before(text("Apple"), true));
    // Empty ones go last either way.
    try std.testing.expect(text("x").before(text(""), false) and text("x").before(text(""), true));
    try std.testing.expect(!text("").before(text("x"), false) and !text("").before(text("x"), true));
    try std.testing.expect(!text("").before(text(""), true));
    const two: SortKey = .{ .number = 2 };
    try std.testing.expect(two.before(.{ .number = 10 }, false) and !two.before(.{ .number = 10 }, true));
}

test slice {
    const lq: ListQuery = .{ .path = "/issues", .state_key = "status", .state = "open", .page = 9, .per_page = 10 };
    const s = slice(lq, 25);
    try std.testing.expectEqual(Slice{ .start = 20, .end = 25, .page = 3, .pages = 3 }, s);
    try std.testing.expectEqual(Slice{ .start = 0, .end = 0, .page = 1, .pages = 1 }, slice(lq, 0));
}
