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
const web = @import("web.zig");

pub const usage =
    \\Usage: lh serve [--port <n>] [--no-open] [--no-auth]
    \\
    \\Show the issues and reviews in the browser. Pages are built from .localhub/
    \\on every request and reload by themselves when it changes. Stop with Ctrl-C.
    \\
    \\Pages: /, /issues, /issues/<n>, /reviews, /reviews/<n>,
    \\/tree/<branch>[/<dir>] (a branch's files), /blob/<branch>/<path> (a file).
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

    var host: []const u8 = "";
    var cookie: []const u8 = "";
    var headers = request.iterateHeaders();
    while (headers.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "host")) host = h.value;
        if (std.ascii.eqlIgnoreCase(h.name, "cookie")) cookie = h.value;
    }

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const reply = try respond(arena, io, .{ .method = request.head.method, .target = request.head.target, .host = host, .cookie = cookie }, state);
    var extra: std.ArrayList(std.http.Header) = .empty;
    try extra.appendSlice(arena, &.{
        .{ .name = "content-type", .value = reply.content_type },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        // Links in issues go to other sites; tell them nothing.
        .{ .name = "referrer-policy", .value = "no-referrer" },
    });
    if (reply.location) |l| try extra.append(arena, .{ .name = "location", .value = l });
    if (reply.set_cookie) |c| try extra.append(arena, .{ .name = "set-cookie", .value = c });
    try request.respond(reply.body, .{ .status = reply.status, .keep_alive = false, .extra_headers = extra.items });
}

const Request = struct {
    method: std.http.Method,
    /// "/issues/3?x"
    target: []const u8,
    host: []const u8,
    cookie: []const u8,
};

const Reply = struct {
    status: std.http.Status,
    content_type: []const u8 = "text/html; charset=utf-8",
    body: []const u8,
    location: ?[]const u8 = null,
    set_cookie: ?[]const u8 = null,
};

const plain = "text/plain; charset=utf-8";

fn respond(arena: std.mem.Allocator, io: Io, req: Request, state: web.State) !Reply {
    if (req.method != .GET and req.method != .HEAD) return .{ .status = .method_not_allowed, .content_type = plain, .body = "Method not allowed\n" };
    if (!hostAllowed(req.host, state.port)) return .{ .status = .forbidden, .content_type = plain, .body = "Forbidden: open lh serve at 127.0.0.1 or localhost\n" };

    const q = std.mem.findScalar(u8, req.target, '?');
    const path = req.target[0 .. q orelse req.target.len];
    const query = if (q) |i| req.target[i + 1 ..] else "";

    // "/auth/<token>?next=/issues/3": set the cookie and go to the page.
    if (std.mem.startsWith(u8, path, "/auth/")) {
        if (state.auth and !sameBytes(path["/auth/".len..], state.token)) return notFound();
        const next = queryValue(query, "next") orelse "/";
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
    if (std.mem.eql(u8, path, "/_state")) {
        return .{ .status = .ok, .content_type = plain, .body = try web.fingerprint(arena, io) };
    }
    const body = web.render(arena, io, path) catch |err|
        return .{ .status = .internal_server_error, .content_type = plain, .body = try std.fmt.allocPrint(arena, "lh could not build this page: {s}\n", .{@errorName(err)}) };
    return if (body) |b| .{ .status = .ok, .body = b } else notFound();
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
    const post = try respond(arena, io, .{ .method = .POST, .target = "/", .host = host, .cookie = "" }, state);
    try std.testing.expectEqual(std.http.Status.method_not_allowed, post.status);

    // Without auth no token is asked for, and /auth/ still leads to the page.
    const open: web.State = .{ .port = 4000, .token = "abc", .auth = false };
    const any = try respond(arena, io, .{ .method = .GET, .target = "/auth/old?next=/issues", .host = "localhost:4000", .cookie = "" }, open);
    try std.testing.expectEqual(std.http.Status.see_other, any.status);
    try std.testing.expect(any.set_cookie == null);
}

test hostAllowed {
    try std.testing.expect(hostAllowed("127.0.0.1:4000", 4000));
    try std.testing.expect(hostAllowed("LocalHost:4000", 4000));
    try std.testing.expect(!hostAllowed("127.0.0.1:4001", 4000));
    try std.testing.expect(!hostAllowed("127.0.0.1", 4000));
    try std.testing.expect(!hostAllowed("evil.example:4000", 4000));
}
