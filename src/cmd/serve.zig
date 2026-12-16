//! `lh serve`: show the issues and reviews in the browser, always current.
//!
//! Listens on 127.0.0.1 only, and answers only requests whose Host is
//! 127.0.0.1 or localhost with its port, which keeps out web pages that
//! point their own host name at 127.0.0.1. Pages need a cookie holding a
//! random token, kept in .localhub/tmp/serve, so other users of the machine
//! cannot read them; "/auth/<token>" sets it. `--no-auth` drops the token.
//! One request is handled at a time, and each connection is closed after
//! its response.

const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const files = @import("../lib/files.zig");
const html = @import("../lib/html.zig");
const paths = @import("../lib/paths.zig");
const refs = @import("../lib/refs.zig");
const web = @import("web.zig");

pub const usage =
    \\Usage: lh serve [--port <n>] [--no-open] [--no-auth]
    \\
    \\Show the issues and reviews in the browser. Pages are built from .localhub/
    \\on every request and reload by themselves when it changes. Stop with Ctrl-C.
    \\
    \\Pages: /, /issues, /issues/<n>, /reviews, /reviews/<n>,
    \\/issues?status=open|blocked|closed|all&q=<title text>&sort=<column>&dir=asc|desc&page=<n>,
    \\/reviews?state=active|done|merged|all&verdict=<verdict|none>&issue=<n>&sort=...&page=<n>,
    \\/commits/<branch> (a branch's commits), /commit/<hash> (a commit's diff),
    \\/tree/<branch>[/<dir>] (a branch's files),/blob/<branch>/<path> (a file).
    \\
    \\Only this machine can connect (127.0.0.1). The URL it prints sets a cookie
    \\with a random token; pages need it, so other users of the machine cannot
    \\read them. While it runs, `--web` on status, issue list/show and review
    \\list/show opens their page here.
    \\
    \\  --port <n>  Port to listen on (default: the last one used, else a free one)
    \\  --no-open   Do not open the browser
    \\  --no-auth   Ask for no token: any user of this machine can read the pages
    \\
;

pub fn run(gpa: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    var port_arg: ?u16 = null;
    var no_open = false;
    var auth = true;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--port")) {
            if (i + 1 >= args.len) cli.fail(io, "--port needs a number", .{});
            i += 1;
            port_arg = std.fmt.parseInt(u16, args[i], 10) catch cli.fail(io, "invalid port: {s}", .{args[i]});
        } else if (std.mem.eql(u8, args[i], "--no-open")) {
            no_open = true;
        } else if (std.mem.eql(u8, args[i], "--no-auth")) {
            auth = false;
        } else {
            cli.fail(io, "unknown argument: {s} (usage: lh serve [--port <n>] [--no-open] [--no-auth])", .{args[i]});
        }
    }

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const previous = try web.readState(arena, io);
    if (previous) |p| {
        if (web.isServing(io, p)) {
            cli.fail(io, "lh serve is already running: {s}", .{try p.url(arena, "/")});
        }
    }
    const token = if (previous) |p| p.token else try newToken(arena, io);

    var server = try listen(io, port_arg, if (previous) |p| p.port else null);
    defer server.deinit(io);
    const state: web.State = .{ .port = server.socket.address.getPort(), .token = token, .auth = auth };

    try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(web.state_path) orelse ".");
    try files.writeAtomic(io, web.state_path, try std.fmt.allocPrint(arena, "{d} {s} {s}\n", .{ state.port, token, if (auth) "auth" else "open" }));

    const url = try state.url(arena, "/");
    try cli.print(io, "Serving {s}  (Ctrl-C to stop)\n", .{url});
    if (!auth) cli.warn(io, "--no-auth: every user of this machine can read these pages", .{});
    if (!no_open and !html.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});

    while (true) {
        const conn = server.accept(io) catch |err| switch (err) {
            error.Canceled => return,
            else => continue,
        };
        defer conn.close(io);
        handle(gpa, io, conn, state) catch {};
    }
}

/// Listen on `port`, else on the last port, else on any free port.
fn listen(io: Io, port: ?u16, last: ?u16) !Io.net.Server {
    if (port) |p| {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(p) };
        return address.listen(io, .{ .reuse_address = true }) catch |err|
            cli.fail(io, "cannot listen on 127.0.0.1:{d}: {s}", .{ p, @errorName(err) });
    }
    if (last) |p| {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(p) };
        if (address.listen(io, .{ .reuse_address = true })) |s| return s else |_| {}
    }
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    return any.listen(io, .{ .reuse_address = true });
}

fn newToken(arena: std.mem.Allocator, io: Io) ![]const u8 {
    var bytes: [16]u8 = undefined;
    try io.randomSecure(&bytes);
    return std.fmt.allocPrint(arena, "{x}", .{&bytes});
}

fn handle(gpa: std.mem.Allocator, io: Io, conn: Io.net.Stream, state: web.State) !void {
    var rbuf: [16 * 1024]u8 = undefined;
    var wbuf: [16 * 1024]u8 = undefined;
    var reader = conn.reader(io, &rbuf);
    var writer = conn.writer(io, &wbuf);
    var server = std.http.Server.init(&reader.interface, &writer.interface);
    var request = try server.receiveHead();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Copied: reading the body makes the head's strings invalid.
    var req: Request = .{ .method = request.head.method, .target = try arena.dupe(u8, request.head.target) };
    var headers = request.iterateHeaders();
    while (headers.next()) |h| {
        const value = try arena.dupe(u8, h.value);
        if (std.ascii.eqlIgnoreCase(h.name, "host")) req.host = value;
        if (std.ascii.eqlIgnoreCase(h.name, "cookie")) req.cookie = value;
        if (std.ascii.eqlIgnoreCase(h.name, "origin")) req.origin = value;
        if (std.ascii.eqlIgnoreCase(h.name, "sec-fetch-site")) req.fetch_site = value;
    }
    if (req.method == .POST) {
        if ((request.head.content_length orelse max_form) >= max_form) return request.respond("Form too large\n", .{ .status = .payload_too_large, .keep_alive = false });
        request.head.expect = null;
        var body_buf: [max_form]u8 = undefined;
        const body_reader = request.readerExpectNone(&body_buf);
        req.form = try body_reader.allocRemaining(arena, .limited(max_form));
    }

    const reply = try respond(arena, io, req, state);
    var extra: std.ArrayList(std.http.Header) = .empty;
    try extra.appendSlice(arena, &.{
        .{ .name = "content-type", .value = reply.content_type },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        // Links in issues go to other sites; tell them nothing. (With
        // "no-referrer", form posts would carry "Origin: null".)
        .{ .name = "referrer-policy", .value = "same-origin" },
    });
    if (reply.location) |l| try extra.append(arena, .{ .name = "location", .value = l });
    if (reply.set_cookie) |c| try extra.append(arena, .{ .name = "set-cookie", .value = c });
    try request.respond(reply.body, .{ .status = reply.status, .keep_alive = false, .extra_headers = extra.items });
}

const Request = struct {
    method: std.http.Method,
    /// "/issues/3?x"
    target: []const u8,
    host: []const u8 = "",
    cookie: []const u8 = "",
    /// Sent by browsers with a form post: the site the form was on.
    origin: []const u8 = "",
    /// Sent by browsers: "same-origin" for a form on this server's pages.
    fetch_site: []const u8 = "",
    /// A posted form, "csrf=...&squash=on".
    form: []const u8 = "",
};

const max_form = 4096;

const Reply = struct {
    status: std.http.Status,
    content_type: []const u8 = "text/html; charset=utf-8",
    body: []const u8,
    location: ?[]const u8 = null,
    set_cookie: ?[]const u8 = null,
};

const plain = "text/plain; charset=utf-8";

fn respond(arena: std.mem.Allocator, io: Io, req: Request, state: web.State) !Reply {
    if (req.method != .GET and req.method != .HEAD and req.method != .POST) return .{ .status = .method_not_allowed, .content_type = plain, .body = "Method not allowed\n" };
    if (!hostAllowed(req.host, state.port)) return .{ .status = .forbidden, .content_type = plain, .body = "Forbidden: open lh serve at 127.0.0.1 or localhost\n" };

    const q = std.mem.findScalar(u8, req.target, '?');
    const path = req.target[0 .. q orelse req.target.len];
    const query = if (q) |i| req.target[i + 1 ..] else "";

    // "/auth/<token>?next=/issues/3": set the cookie and go to the page.
    if (std.mem.startsWith(u8, path, "/auth/")) {
        if (state.auth and !sameBytes(path["/auth/".len..], state.token)) return notFound();
        const next = try refs.decode(arena, queryValue(query, "next") orelse "/") orelse return notFound();
        if (!localPath(next)) return notFound();
        var name_buf: [16]u8 = undefined;
        return .{
            .status = .see_other,
            .content_type = plain,
            .body = "",
            .location = next,
            .set_cookie = if (state.auth) try std.fmt.allocPrint(arena, "{s}={s}; Path=/; HttpOnly; SameSite=Strict", .{ state.cookieName(&name_buf), state.token }) else null,
        };
    }
    if (state.auth and !hasToken(req.cookie, state)) {
        return .{ .status = .unauthorized, .body = "<!DOCTYPE html><meta charset=\"utf-8\"><title>LocalHub</title><p>Open the URL that <code>lh serve</code> printed, or run <code>lh status --web</code>.</p>\n" };
    }
    var csrf_buf: [64]u8 = undefined;
    const csrf = web.csrfToken(&csrf_buf, state.token);
    if (req.method == .POST) return post(arena, io, req, path, state, csrf);
    if (std.mem.eql(u8, path, "/_state")) {
        return .{ .status = .ok, .content_type = plain, .body = try web.fingerprint(arena, io) };
    }
    const body = web.render(arena, io, path, query, csrf) catch |err|
        return .{ .status = .internal_server_error, .content_type = plain, .body = try std.fmt.allocPrint(arena, "lh could not build this page: {s}\n", .{@errorName(err)}) };
    return if (body) |b| .{ .status = .ok, .body = b } else notFound();
}

/// A form post. Only from this server's pages: the browser's Origin must be
/// this server, and the form must carry the value only its pages hold.
/// "/reviews/<n>/merge" runs `lh review merge <n>` with the options ticked.
fn post(arena: std.mem.Allocator, io: Io, req: Request, path: []const u8, state: web.State, csrf: []const u8) !Reply {
    const forbidden: Reply = .{ .status = .forbidden, .content_type = plain, .body = "Forbidden: the form did not come from this lh serve\n" };
    const same_origin = if (req.fetch_site.len > 0)
        std.mem.eql(u8, req.fetch_site, "same-origin")
    else
        std.mem.startsWith(u8, req.origin, "http://") and hostAllowed(req.origin["http://".len..], state.port);
    if (!same_origin) return forbidden;
    if (!sameBytes(queryValue(req.form, "csrf") orelse "", csrf)) return forbidden;

    const action = try formAction(arena, path, req.form) orelse return notFound();
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, try std.process.executablePathAlloc(io, arena));
    try argv.appendSlice(arena, action.args);
    // In the project root, the server's cwd, where the diff's paths resolve.
    const result = try std.process.run(arena, io, .{ .argv = argv.items });
    const ok = switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (ok) return .{ .status = .see_other, .content_type = plain, .body = "", .location = action.back };

    var aw: Io.Writer.Allocating = .init(arena);
    const w = &aw.writer;
    try html.pageStart(w, action.failed, "", null);
    try w.print("<h1>{s}</h1>\n<p>Nothing was changed.</p>\n<pre><code>", .{action.failed});
    try html.escaped(w, result.stdout);
    try html.escaped(w, result.stderr);
    try w.print("</code></pre>\n<p><a href=\"{s}\">Back</a></p>\n", .{action.back});
    try html.pageEnd(w);
    return .{ .status = .conflict, .body = aw.written() };
}

/// The lh command a form post runs, the page to go back to, and the
/// heading if the command fails.
const Action = struct {
    args: []const []const u8,
    back: []const u8,
    failed: []const u8,
};

/// What a post to `path` with `form` does; null if it is not one of:
/// /reviews/<n>/merge     squash, keep_open, delete_branch: lh review merge
/// /reviews/<n>/verdict   verdict=approve|request-changes|cancel
/// /issues/<n>/comment    text: lh issue comment
fn formAction(arena: std.mem.Allocator, path: []const u8, form: []const u8) !?Action {
    if (!std.mem.startsWith(u8, path, "/")) return null;
    var parts = std.mem.splitScalar(u8, path[1..], '/');
    const kind = parts.next() orelse return null;
    const id = parts.next() orelse return null;
    const verb = parts.next() orelse return null;
    if (parts.next() != null or id.len == 0 or id.len > 9) return null;
    for (id) |c| if (!std.ascii.isDigit(c)) return null;

    if (std.mem.eql(u8, kind, "reviews")) {
        const back = try std.fmt.allocPrint(arena, "/reviews/{s}", .{id});
        if (std.mem.eql(u8, verb, "merge")) {
            var args: std.ArrayList([]const u8) = .empty;
            try args.appendSlice(arena, &.{ "review", "merge", id });
            for ([_]struct { []const u8, []const u8 }{ .{ "squash", "--squash" }, .{ "keep_open", "--keep-open" }, .{ "delete_branch", "--delete-branch" } }) |opt| {
                if (queryValue(form, opt[0]) != null) try args.append(arena, opt[1]);
            }
            return .{ .args = args.items, .back = back, .failed = "Merge failed" };
        }
        if (std.mem.eql(u8, verb, "verdict")) {
            const v = queryValue(form, "verdict") orelse return null;
            const args: []const []const u8 = if (std.mem.eql(u8, v, "cancel"))
                try arena.dupe([]const u8, &.{ "review", "cancel", id })
            else if (std.mem.eql(u8, v, "approve") or std.mem.eql(u8, v, "request-changes"))
                try arena.dupe([]const u8, &.{ "review", "verdict", id, v })
            else
                return null;
            return .{ .args = args, .back = back, .failed = "The verdict was not set" };
        }
        if (std.mem.eql(u8, verb, "finding")) {
            const perspective = try formText(arena, queryValue(form, "perspective") orelse "") orelse return null;
            const text = try formText(arena, queryValue(form, "text") orelse "") orelse return null;
            var args: std.ArrayList([]const u8) = .empty;
            try args.appendSlice(arena, &.{ "review", "add", id, perspective, text });
            if (queryValue(form, "at")) |raw| {
                const at = try formText(arena, raw) orelse return null;
                if (at.len > 0) try args.appendSlice(arena, &.{ "--at", at });
            }
            return .{ .args = args.items, .back = back, .failed = "The comment was not added" };
        }
        if (std.mem.eql(u8, verb, "resolve") or std.mem.eql(u8, verb, "reply")) {
            const finding = try formText(arena, queryValue(form, "finding") orelse "") orelse return null;
            const in = queryValue(form, "in") orelse "";
            if (finding.len == 0 or in.len > 9) return null;
            for (in) |c| if (!std.ascii.isDigit(c)) return null;
            // Back to the page the button was on, at the finding, or at `next`.
            const page = try std.fmt.allocPrint(arena, "/reviews/{s}{s}", .{
                if (in.len > 0) in else id,
                try findingAnchor(arena, id, finding, queryValue(form, "next") orelse ""),
            });
            if (std.mem.eql(u8, verb, "reply")) {
                const text = try formText(arena, queryValue(form, "text") orelse "") orelse return null;
                return .{ .args = try arena.dupe([]const u8, &.{ "review", "reply", id, finding, text }), .back = page, .failed = "The reply was not added" };
            }
            const do = queryValue(form, "do") orelse return null;
            if (std.mem.eql(u8, do, "unresolve")) {
                return .{ .args = try arena.dupe([]const u8, &.{ "review", "unresolve", id, finding }), .back = page, .failed = "The finding was not reopened" };
            }
            if (!std.mem.eql(u8, do, "resolve")) return null;
            var args: std.ArrayList([]const u8) = .empty;
            try args.appendSlice(arena, &.{ "review", "resolve", id, finding });
            if (in.len > 0) try args.appendSlice(arena, &.{ "--in", in });
            return .{ .args = args.items, .back = page, .failed = "The finding was not resolved" };
        }
    }
    if (std.mem.eql(u8, kind, "issues") and std.mem.eql(u8, verb, "comment")) {
        const text = try formText(arena, queryValue(form, "text") orelse "") orelse return null;
        return .{
            .args = try arena.dupe([]const u8, &.{ "issue", "comment", id, text }),
            .back = try std.fmt.allocPrint(arena, "/issues/{s}", .{id}),
            .failed = "The comment was not added",
        };
    }
    return null;
}

/// "#" and the element id `next`, or else the one of review `id`'s
/// `finding`: "#c1-security.2". Empty if that is not a plain id, since it
/// goes into a header.
fn findingAnchor(arena: std.mem.Allocator, id: []const u8, finding: []const u8, next: []const u8) ![]const u8 {
    const anchor = if (next.len > 0) next else try std.fmt.allocPrint(arena, "c{d}-{s}", .{ try std.fmt.parseInt(u32, id, 10), finding });
    for (anchor) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return "";
    }
    return std.fmt.allocPrint(arena, "#{s}", .{anchor});
}

/// A form field's value: "+" is a space, "%0D%0A" a line break. Null if
/// it is malformed or holds other control characters.
fn formText(arena: std.mem.Allocator, raw: []const u8) !?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        var c = raw[i];
        if (c == '+') {
            c = ' ';
        } else if (c == '%') {
            if (i + 2 >= raw.len) return null;
            c = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch return null;
            i += 2;
        }
        if (c == '\r') continue;
        if (std.ascii.isControl(c) and c != '\n' and c != '\t') return null;
        try out.append(arena, c);
    }
    return out.items;
}

fn notFound() Reply {
    return .{ .status = .not_found, .body = "<!DOCTYPE html><meta charset=\"utf-8\"><title>Not found</title><p>Not found. <a href=\"/\">LocalHub overview</a></p>\n" };
}

/// "127.0.0.1:<port>" or "localhost:<port>".
fn hostAllowed(host: []const u8, port: u16) bool {
    const colon = std.mem.findScalarLast(u8, host, ':') orelse return false;
    const name = host[0..colon];
    if (!std.mem.eql(u8, name, "127.0.0.1") and !std.ascii.eqlIgnoreCase(name, "localhost")) return false;
    return (std.fmt.parseInt(u16, host[colon + 1 ..], 10) catch return false) == port;
}

/// Whether the Cookie header holds lh_<port>=<token>.
fn hasToken(cookie: []const u8, state: web.State) bool {
    var name_buf: [16]u8 = undefined;
    const name = state.cookieName(&name_buf);
    var it = std.mem.splitScalar(u8, cookie, ';');
    while (it.next()) |raw| {
        const pair = std.mem.trim(u8, raw, " ");
        if (pair.len > name.len and std.mem.startsWith(u8, pair, name) and pair[name.len] == '=') {
            if (sameBytes(pair[name.len + 1 ..], state.token)) return true;
        }
    }
    return false;
}

/// Compare every byte, so the time taken does not tell how much matched.
fn sameBytes(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var diff: u8 = 0;
    for (a, b) |x, y| diff |= x ^ y;
    return diff == 0;
}

/// The value of `key` in "a=1&next=/x", as written.
fn queryValue(query: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        if (pair.len > key.len and std.mem.startsWith(u8, pair, key) and pair[key.len] == '=') return pair[key.len + 1 ..];
    }
    return null;
}

/// A path on this site to redirect to: not "//host", nothing to break the header.
fn localPath(p: []const u8) bool {
    if (p.len == 0 or p[0] != '/' or std.mem.startsWith(u8, p, "//")) return false;
    for (p) |c| {
        if (c == '\\' or c <= ' ' or c == 0x7f) return false;
    }
    return true;
}

test respond {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    const state: web.State = .{ .port = 4000, .token = "abc", .auth = true };
    const host = "127.0.0.1:4000";

    const login = try respond(arena, io, .{ .method = .GET, .target = "/auth/abc?next=/issues/3", .host = host, .cookie = "" }, state);
    try std.testing.expectEqual(std.http.Status.see_other, login.status);
    try std.testing.expectEqualStrings("/issues/3", login.location orelse "");
    try std.testing.expectEqualStrings("lh_4000=abc; Path=/; HttpOnly; SameSite=Strict", login.set_cookie orelse "");

    const bad = try respond(arena, io, .{ .method = .GET, .target = "/auth/abd", .host = host, .cookie = "" }, state);
    try std.testing.expectEqual(std.http.Status.not_found, bad.status);
    const away = try respond(arena, io, .{ .method = .GET, .target = "/auth/abc?next=//evil.example", .host = host, .cookie = "" }, state);
    try std.testing.expectEqual(std.http.Status.not_found, away.status);
    const no_cookie = try respond(arena, io, .{ .method = .GET, .target = "/_state", .host = host, .cookie = "x=1" }, state);
    try std.testing.expectEqual(std.http.Status.unauthorized, no_cookie.status);
    const other_port = try respond(arena, io, .{ .method = .GET, .target = "/_state", .host = host, .cookie = "lh_4001=abc" }, state);
    try std.testing.expectEqual(std.http.Status.unauthorized, other_port.status);
    const rebound = try respond(arena, io, .{ .method = .GET, .target = "/_state", .host = "evil.example:4000", .cookie = "lh_4000=abc" }, state);
    try std.testing.expectEqual(std.http.Status.forbidden, rebound.status);
    const put = try respond(arena, io, .{ .method = .PUT, .target = "/", .host = host, .cookie = "lh_4000=abc" }, state);
    try std.testing.expectEqual(std.http.Status.method_not_allowed, put.status);

    // A form post must come from a page of this server.
    var csrf_buf: [64]u8 = undefined;
    const form = try std.fmt.allocPrint(arena, "csrf={s}", .{web.csrfToken(&csrf_buf, "abc")});
    const no_cookie_post = try respond(arena, io, .{ .method = .POST, .target = "/reviews/1/merge", .host = host, .origin = "http://127.0.0.1:4000", .form = form }, state);
    try std.testing.expectEqual(std.http.Status.unauthorized, no_cookie_post.status);
    for ([_][2][]const u8{
        .{ "", form }, // no Origin
        .{ "http://evil.example", form },
        .{ "http://127.0.0.1:4000", "csrf=abc" },
        .{ "http://127.0.0.1:4000", "" },
    }) |c| {
        const r = try respond(arena, io, .{ .method = .POST, .target = "/reviews/1/merge", .host = host, .cookie = "lh_4000=abc", .origin = c[0], .form = c[1] }, state);
        try std.testing.expectEqual(std.http.Status.forbidden, r.status);
    }
    const cross = try respond(arena, io, .{ .method = .POST, .target = "/reviews/1/merge", .host = host, .cookie = "lh_4000=abc", .origin = "http://127.0.0.1:4000", .fetch_site = "cross-site", .form = form }, state);
    try std.testing.expectEqual(std.http.Status.forbidden, cross.status);
    const elsewhere = try respond(arena, io, .{ .method = .POST, .target = "/reviews/x/merge", .host = host, .cookie = "lh_4000=abc", .origin = "http://localhost:4000", .form = form }, state);
    try std.testing.expectEqual(std.http.Status.not_found, elsewhere.status);

    // Without auth no token is asked for, and /auth/ still leads to the page.
    const open: web.State = .{ .port = 4000, .token = "abc", .auth = false };
    const any = try respond(arena, io, .{ .method = .GET, .target = "/auth/old?next=/issues", .host = "localhost:4000", .cookie = "" }, open);
    try std.testing.expectEqual(std.http.Status.see_other, any.status);
    try std.testing.expect(any.set_cookie == null);
}

test formAction {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const expectArgs = struct {
        fn f(want: []const []const u8, got: ?Action) !void {
            const a = got orelse return error.TestUnexpectedResult;
            try std.testing.expectEqual(want.len, a.args.len);
            for (want, a.args) |x, y| try std.testing.expectEqualStrings(x, y);
        }
    }.f;

    try expectArgs(&.{ "review", "merge", "2", "--squash" }, try formAction(arena, "/reviews/2/merge", "csrf=x&squash=on"));
    try expectArgs(&.{ "review", "verdict", "2", "request-changes" }, try formAction(arena, "/reviews/2/verdict", "verdict=request-changes"));
    try expectArgs(&.{ "review", "cancel", "2" }, try formAction(arena, "/reviews/2/verdict", "verdict=cancel"));
    try expectArgs(&.{ "issue", "comment", "3", "a b\n100%" }, try formAction(arena, "/issues/3/comment", "csrf=x&text=a+b%0D%0A100%25"));
    try std.testing.expectEqualStrings("/issues/3", (try formAction(arena, "/issues/3/comment", "text=x") orelse return error.TestUnexpectedResult).back);
    try expectArgs(&.{ "review", "add", "2", "human", "why?", "--at", "src/a.zig:12" }, try formAction(arena, "/reviews/2/finding", "perspective=human&text=why%3F&at=src%2Fa.zig%3A12"));
    try expectArgs(&.{ "review", "add", "2", "human", "ok" }, try formAction(arena, "/reviews/2/finding", "perspective=human&text=ok&at="));
    const res = try formAction(arena, "/reviews/1/resolve", "finding=security.2&in=003&do=resolve");
    try expectArgs(&.{ "review", "resolve", "1", "security.2", "--in", "003" }, res);
    try std.testing.expectEqualStrings("/reviews/003#c1-security.2", (res orelse return error.TestUnexpectedResult).back);
    const then = try formAction(arena, "/reviews/1/resolve", "finding=security.2&in=003&do=resolve&next=c3-style.1");
    try std.testing.expectEqualStrings("/reviews/003#c3-style.1", (then orelse return error.TestUnexpectedResult).back);
    const odd = try formAction(arena, "/reviews/1/resolve", "finding=security.2&in=003&do=resolve&next=x%0D%0Ay");
    try std.testing.expectEqualStrings("/reviews/003", (odd orelse return error.TestUnexpectedResult).back);
    try expectArgs(&.{ "review", "unresolve", "1", "style.1" }, try formAction(arena, "/reviews/1/resolve", "finding=style.1&in=&do=unresolve"));
    try std.testing.expect(try formAction(arena, "/reviews/1/resolve", "finding=style.1&in=x&do=resolve") == null);
    try expectArgs(&.{ "review", "reply", "1", "style.1", "on purpose" }, try formAction(arena, "/reviews/1/reply", "finding=style.1&in=2&text=on+purpose"));
    try std.testing.expect(try formAction(arena, "/reviews/1/resolve", "finding=style.1&do=drop") == null);

    try std.testing.expect(try formAction(arena, "/reviews/2/verdict", "verdict=maybe") == null);
    try std.testing.expect(try formAction(arena, "/issues/3/comment", "text=%00") == null);
    try std.testing.expect(try formAction(arena, "/issues/3/comment", "text=%4") == null);
    try std.testing.expect(try formAction(arena, "/issues/3/delete", "") == null);
    try std.testing.expect(try formAction(arena, "/issues/-1/comment", "text=x") == null);
    try std.testing.expect(try formAction(arena, "/reviews/2/merge/x", "") == null);
}

test hostAllowed {
    try std.testing.expect(hostAllowed("127.0.0.1:4000", 4000));
    try std.testing.expect(hostAllowed("LocalHost:4000", 4000));
    try std.testing.expect(!hostAllowed("127.0.0.1:4001", 4000));
    try std.testing.expect(!hostAllowed("127.0.0.1", 4000));
    try std.testing.expect(!hostAllowed("evil.example:4000", 4000));
}
