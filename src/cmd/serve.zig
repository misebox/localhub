//! `lh serve`: show the issues and reviews in the browser, always current.
//!
//! Listens on 127.0.0.1 only. Every URL starts with a random token kept in
//! .localhub/tmp/serve, so other programs and web pages cannot read the
//! pages without it. One request is handled at a time, and each connection
//! is closed after its response.

const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const files = @import("../lib/files.zig");
const html = @import("../lib/html.zig");
const web = @import("web.zig");

pub const usage =
    \\Usage: lh serve [--port <n>] [--no-open]
    \\
    \\Show the issues and reviews in the browser. Pages are built from .localhub/
    \\on every request and reload by themselves when it changes. Stop with Ctrl-C.
    \\
    \\Only this machine can connect (127.0.0.1), and every URL carries a random
    \\token. While it runs, `--web` on status, issue list/show and review
    \\list/show opens their page here.
    \\
    \\  --port <n>  Port to listen on (default: the last one used, else a free one)
    \\  --no-open   Do not open the browser
    \\
;

pub fn run(gpa: std.mem.Allocator, io: Io, args: []const [:0]const u8) !void {
    var port_arg: ?u16 = null;
    var no_open = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--port")) {
            if (i + 1 >= args.len) cli.fail(io, "--port needs a number", .{});
            i += 1;
            port_arg = std.fmt.parseInt(u16, args[i], 10) catch cli.fail(io, "invalid port: {s}", .{args[i]});
        } else if (std.mem.eql(u8, args[i], "--no-open")) {
            no_open = true;
        } else {
            cli.fail(io, "unknown argument: {s} (usage: lh serve [--port <n>] [--no-open])", .{args[i]});
        }
    }

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const previous = try web.readState(arena, io);
    if (previous) |p| {
        if (web.isServing(arena, io, p)) {
            cli.fail(io, "lh serve is already running: http://127.0.0.1:{d}/{s}/", .{ p.port, p.token });
        }
    }
    const token = if (previous) |p| p.token else try newToken(arena, io);

    var server = try listen(io, port_arg, if (previous) |p| p.port else null);
    defer server.deinit(io);
    const port = server.socket.address.getPort();

    try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(web.state_path) orelse ".");
    try files.writeAtomic(io, web.state_path, try std.fmt.allocPrint(arena, "{d} {s}\n", .{ port, token }));

    const url = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/{s}/", .{ port, token });
    try cli.print(io, "Serving {s}  (Ctrl-C to stop)\n", .{url});
    if (!no_open and !html.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});

    while (true) {
        const conn = server.accept(io) catch |err| switch (err) {
            error.Canceled => return,
            else => continue,
        };
        defer conn.close(io);
        handle(gpa, io, conn, token) catch {};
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

fn handle(gpa: std.mem.Allocator, io: Io, conn: Io.net.Stream, token: []const u8) !void {
    var rbuf: [16 * 1024]u8 = undefined;
    var wbuf: [16 * 1024]u8 = undefined;
    var reader = conn.reader(io, &rbuf);
    var writer = conn.writer(io, &wbuf);
    var server = std.http.Server.init(&reader.interface, &writer.interface);
    var request = try server.receiveHead();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const reply = try respond(arena, io, request.head.method, request.head.target, token);
    try request.respond(reply.body, .{
        .status = reply.status,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = reply.content_type },
            .{ .name = "cache-control", .value = "no-store" },
            .{ .name = "x-content-type-options", .value = "nosniff" },
            // Links in issues go to other sites; do not give them the token.
            .{ .name = "referrer-policy", .value = "no-referrer" },
        },
    });
}

const Reply = struct {
    status: std.http.Status,
    content_type: []const u8 = "text/html; charset=utf-8",
    body: []const u8,
};

/// The response for `target` ("/<token>/issue-001.html?x").
fn respond(arena: std.mem.Allocator, io: Io, method: std.http.Method, target: []const u8, token: []const u8) !Reply {
    const plain = "text/plain; charset=utf-8";
    if (method != .GET and method != .HEAD) return .{ .status = .method_not_allowed, .content_type = plain, .body = "Method not allowed\n" };

    const path = target[0 .. std.mem.findScalar(u8, target, '?') orelse target.len];
    const name = pageOf(path, token) orelse return .{ .status = .not_found, .content_type = plain, .body = "Not found\n" };

    if (std.mem.eql(u8, name, "_state")) {
        return .{ .status = .ok, .content_type = plain, .body = try web.fingerprint(arena, io) };
    }
    const body = web.render(arena, io, name) catch |err|
        return .{ .status = .internal_server_error, .content_type = plain, .body = try std.fmt.allocPrint(arena, "lh could not build this page: {s}\n", .{@errorName(err)}) };
    return if (body) |b|
        .{ .status = .ok, .body = b }
    else
        .{ .status = .not_found, .body = "<!DOCTYPE html><meta charset=\"utf-8\"><title>Not found</title><p>Not found. <a href=\"index.html\">LocalHub overview</a></p>\n" };
}

/// "/<token>/issues.html" -> "issues.html"; "/<token>/" -> "". Null if the
/// token is missing or wrong. Only file pages ("blob/...") are below the top.
fn pageOf(path: []const u8, token: []const u8) ?[]const u8 {
    if (path.len < token.len + 2 or path[0] != '/') return null;
    // Compare every byte, so the time taken does not tell how much matched.
    var diff: u8 = 0;
    for (path[1 .. 1 + token.len], token) |a, b| diff |= a ^ b;
    if (diff != 0) return null;
    if (path[1 + token.len] != '/') return null;
    const name = path[token.len + 2 ..];
    if (std.mem.findScalar(u8, name, '/') != null and !std.mem.startsWith(u8, name, "blob/")) return null;
    return name;
}

test pageOf {
    try std.testing.expectEqualStrings("issues.html", pageOf("/abc/issues.html", "abc") orelse "x");
    try std.testing.expectEqualStrings("", pageOf("/abc/", "abc") orelse "x");
    try std.testing.expect(pageOf("/abd/issues.html", "abc") == null);
    try std.testing.expect(pageOf("/abc", "abc") == null);
    try std.testing.expect(pageOf("/abc/../x", "abc") == null);
    try std.testing.expect(pageOf("/issues.html", "abc") == null);
    try std.testing.expectEqualStrings("blob/main/a.zig", pageOf("/abc/blob/main/a.zig", "abc") orelse "x");
    try std.testing.expect(pageOf("/abc/x/a.zig", "abc") == null);
}
