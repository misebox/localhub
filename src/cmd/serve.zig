//! `lh serve`: the web pages and their API.
//!
//! Listens on 127.0.0.1 only, and answers only requests whose Host is 127.0.0.1 or
//! localhost with its port, which keeps out web pages that point their own host
//! name at 127.0.0.1. Requests need a cookie holding a random token, kept in
//! $XDG_STATE_HOME/localhub/serve, so other users of the machine cannot read the data;
//! "/auth/<token>" sets it. `--no-auth` drops the token. What changes data must
//! come from a page of this server.

const std = @import("std");
const Io = std.Io;
const app_mod = @import("../lib/app.zig");
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const Context = @import("../api/context.zig").Context;
const date = @import("../lib/date.zig");
const db_mod = @import("../lib/db.zig");
const git = @import("../lib/git.zig");
const global_config = @import("../lib/global_config.zig");
const GitCache = @import("../lib/git_cache.zig").GitCache;
const migrate = @import("../lib/migrate.zig");
const paths = @import("../lib/paths.zig");
const patterns = @import("../lib/patterns.zig");
const policy = @import("../lib/policy.zig");
const Query = @import("../api/query.zig").Query;
const refs = @import("../lib/refs.zig");
const router = @import("../api/router.zig");
const running = @import("../lib/running.zig");
const web = @import("../lib/web.zig");

const Allocator = std.mem.Allocator;
const App = app_mod.App;
const Header = std.http.Header;
const Range = db_mod.attachments.Range;
const Status = std.http.Status;

const syntax = "lh serve [--port <n>] [--no-open] [--no-auth]";
/// How often it looks for new commits of proposals.
const watch_seconds = 2;

pub const usage =
    \\Usage: lh serve [--port <n>] [--no-open] [--no-auth]
    \\
    \\Show the issues and proposals in the browser, and change them there. The pages
    \\follow changes made elsewhere. While it runs, Proposal Check runs on new
    \\commits of proposals. Stop with Ctrl-C.
    \\
    \\Only this machine can connect (127.0.0.1). The URL it prints sets a cookie
    \\with a random token; pages need it, so other users of the machine cannot
    \\read them.
    \\
    \\  --port <n>  Port to listen on (default: the last one used, else a free one)
    \\  --no-open   Do not open the browser
    \\  --no-auth   Ask for no token: any user of this machine can read the pages
    \\              and change the data
    \\
;

pub fn run(init: std.process.Init, args: []const [:0]const u8) !void {
    const io = init.io;
    var port_arg: ?u16 = null;
    var opens_browser = true;
    var auth = true;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--port")) {
            i += 1;
            if (i == args.len) cli.fail(io, "--port needs a number", .{});
            port_arg = std.fmt.parseInt(u16, args[i], 10) catch cli.fail(io, "invalid port: {s}", .{args[i]});
        } else if (std.mem.eql(u8, args[i], "--no-open")) {
            opens_browser = false;
        } else if (std.mem.eql(u8, args[i], "--no-auth")) {
            auth = false;
        } else cli.fail(io, "unknown argument: {s} (usage: " ++ syntax ++ ")", .{args[i]});
    }
    if (migrate.isNeeded(io)) {
        cli.fail(io, "the issues of this project are still in files: run `lh update` first", .{});
    }

    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Paths in requests are from the root of the project.
    paths.invocation_dir = try std.process.currentPathAlloc(io, arena);

    const dirs = try global_config.Dirs.fromEnviron(arena, init.environ_map);
    const previous = try web.readState(arena, io, dirs);
    if (previous) |last| {
        if (web.isServing(io, last)) cli.fail(io, "lh serve is already running: {s}", .{try last.url(arena, "/")});
    }
    var listener = try listen(io, port_arg, if (previous) |last| last.port else null);
    defer listener.deinit(io);
    var server: Server = .{
        .gpa = init.gpa,
        .io = io,
        .state = .{
            .port = listener.socket.address.getPort(),
            .token = if (previous) |last| last.token else try newToken(arena, io),
            .auth = auth,
        },
        .user_name = try app_mod.findUserName(arena, io, init.environ_map.get("HOME")),
        .cache = .init(init.gpa),
        .environ = init.environ_map,
    };
    defer server.cache.deinit();
    try web.writeState(arena, io, dirs, server.state);

    const url = try server.state.url(arena, "/");
    try cli.print(io, "Serving {s}  (Ctrl-C to stop)\n", .{url});
    if (!auth) cli.warn(io, "--no-auth: every user of this machine can read and change the data", .{});
    if (opens_browser and !web.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});

    var connections: Io.Group = .init;
    defer connections.cancel(io);
    connections.concurrent(io, Server.watch, .{&server}) catch cli.warn(io, "Proposal Check will not run on new commits", .{});
    while (true) {
        const connection = listener.accept(io) catch |err| switch (err) {
            error.Canceled => return,
            else => continue,
        };
        // A browser keeps spare connections open, which must not stop the others.
        connections.concurrent(io, Server.handle, .{ &server, connection }) catch try server.handle(connection);
    }
}

/// Listens on `port`, else on the last port, else on any free port.
fn listen(io: Io, port: ?u16, last: ?u16) !Io.net.Server {
    if (port) |number| {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(number) };
        return address.listen(io, .{ .reuse_address = true }) catch |err|
            cli.fail(io, "cannot listen on 127.0.0.1:{d}: {t}", .{ number, err });
    }
    if (last) |number| {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(number) };
        if (address.listen(io, .{ .reuse_address = true })) |listener| return listener else |_| {}
    }
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    return any.listen(io, .{ .reuse_address = true });
}

fn newToken(arena: Allocator, io: Io) ![]const u8 {
    var bytes: [16]u8 = undefined;
    try io.randomSecure(&bytes);
    return std.fmt.allocPrint(arena, "{x}", .{&bytes});
}

// ---- Connections ----

const Request = struct {
    method: std.http.Method,
    /// "/api/items?kind=issue"
    target: []const u8,
    host: []const u8 = "",
    cookie: []const u8 = "",
    /// Sent by browsers: the site of the page that makes the request.
    origin: []const u8 = "",
    fetch_site: []const u8 = "",
    range: []const u8 = "",
    body: []const u8 = "",

    fn path(request: Request) []const u8 {
        return request.target[0 .. std.mem.findScalar(u8, request.target, '?') orelse request.target.len];
    }

    fn query(request: Request) Query {
        return .{ .text = request.target[@min(request.path().len + 1, request.target.len)..] };
    }

    fn isRead(request: Request) bool {
        return request.method == .GET or request.method == .HEAD;
    }
};

const Reply = struct {
    status: Status = .ok,
    content_type: []const u8 = "application/json",
    body: []const u8 = "",
    /// Sent instead of `body`.
    file: ?struct { attachment: db_mod.attachments.Attachment, range: Range } = null,
    headers: []const Header = &.{},
};

const Server = struct {
    gpa: Allocator,
    io: Io,
    state: web.State,
    user_name: []const u8,
    cache: GitCache,
    /// Held while a request is answered, but not while it is read or the reply is sent.
    mutex: Io.Mutex = .init,
    /// What commands run with.
    environ: *const std.process.Environ.Map,

    /// Starts Proposal Check on new commits of proposals, until it is cancelled.
    fn watch(server: *Server) Io.Cancelable!void {
        while (true) {
            try server.io.sleep(.fromSeconds(watch_seconds), .awake);
            server.checkNewCommits() catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => std.log.warn("Proposal Check of new commits: {t}", .{err}),
            };
        }
    }

    fn checkNewCommits(server: *Server) !void {
        var arena_state: std.heap.ArenaAllocator = .init(server.gpa);
        defer arena_state.deinit();
        try server.mutex.lock(server.io);
        defer server.mutex.unlock(server.io);
        var app = try server.openApp(arena_state.allocator(), &date.utcNow(server.io));
        defer app.close();
        try running.checkNewCommits(&app);
    }

    fn openApp(server: *Server, arena: Allocator, at: *const [20]u8) !App {
        const by: db_mod.By = .{ .author = .{ .kind = .human, .name = server.user_name }, .at = at };
        var app = try App.open(server.gpa, arena, server.io, by);
        app.environ = server.environ;
        return app;
    }

    /// Answers one request and closes the connection.
    fn handle(server: *Server, connection: Io.net.Stream) Io.Cancelable!void {
        defer connection.close(server.io);
        server.answer(connection) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // The browser went away.
            else => {},
        };
    }

    fn answer(server: *Server, connection: Io.net.Stream) !void {
        var read_buffer: [16 << 10]u8 = undefined;
        var write_buffer: [16 << 10]u8 = undefined;
        var reader = connection.reader(server.io, &read_buffer);
        var writer = connection.writer(server.io, &write_buffer);
        var http: std.http.Server = .init(&reader.interface, &writer.interface);
        var incoming = try http.receiveHead();

        var arena_state: std.heap.ArenaAllocator = .init(server.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var request = try readHead(arena, &incoming);
        const reply = try checkAccess(arena, request, server.state) orelse blk: {
            if (incoming.head.method.requestHasBody()) {
                request.body = try readBody(arena, &incoming) orelse
                    break :blk try apiRefusal(arena, .payload_too_large, "file_too_large", "a file can be 100 MB at most");
            }
            try server.mutex.lock(server.io);
            defer server.mutex.unlock(server.io);
            break :blk try server.replyTo(arena, request);
        };
        const options: std.http.Server.Request.RespondOptions = .{
            .status = reply.status,
            .keep_alive = false,
            .extra_headers = try std.mem.concat(arena, Header, &.{
                &.{
                    .{ .name = "content-type", .value = reply.content_type },
                    .{ .name = "cache-control", .value = "no-store" },
                    .{ .name = "x-content-type-options", .value = "nosniff" },
                    // Links in issues go to other sites; tell them nothing.
                    .{ .name = "referrer-policy", .value = "same-origin" },
                },
                reply.headers,
            }),
        };
        const file = reply.file orelse return incoming.respond(reply.body, options);

        var db: db_mod.Db = try .open(server.gpa, db_mod.db_path);
        defer db.close();
        var body = try incoming.respondStreaming(&.{}, .{
            .content_length = file.range.end - file.range.start,
            .respond_options = options,
        });
        if (request.method != .HEAD) try db_mod.attachments.write(&db, file.attachment, file.range, &body.writer);
        try writer.interface.flush();
    }

    fn replyTo(server: *Server, arena: Allocator, request: Request) !Reply {
        const path = request.path();
        if (assetOf(path)) |asset| return asset;
        const is_api = std.mem.startsWith(u8, path, "/api/");
        if (std.mem.eql(u8, path, "/api/revision")) return .{ .body = try readRevision(arena, server.io) };

        const at = date.utcNow(server.io);
        var app = server.openApp(arena, &at) catch |err|
            return apiRefusal(arena, .internal_server_error, "internal_error", @errorName(err));
        defer app.close();
        if (is_api) {
            const context: Context = .{ .app = &app, .cache = &server.cache };
            const result = try router.answer(context, .{
                .method = request.method,
                .path = path,
                .query = request.query(),
                .body = request.body,
            });
            return .{ .status = result.status, .body = result.body };
        }
        if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "this page can only be read");
        if (std.mem.startsWith(u8, path, "/files/")) return sendFile(&app, request);
        if (try oldPage(&app, path)) |new| return redirect(arena, new, null);
        return page;
    }
};

fn readHead(arena: Allocator, incoming: *std.http.Server.Request) !Request {
    // Copied: reading the body makes the strings of the head invalid.
    var request: Request = .{ .method = incoming.head.method, .target = try arena.dupe(u8, incoming.head.target) };
    var headers = incoming.iterateHeaders();
    while (headers.next()) |header| {
        inline for (.{
            .{ "host", "host" },
            .{ "cookie", "cookie" },
            .{ "origin", "origin" },
            .{ "sec-fetch-site", "fetch_site" },
            .{ "range", "range" },
        }) |known| {
            if (std.ascii.eqlIgnoreCase(header.name, known[0])) @field(request, known[1]) = try arena.dupe(u8, header.value);
        }
    }
    return request;
}

/// Null if it is too large. It is read to its end, as a browser shows no answer before.
fn readBody(arena: Allocator, incoming: *std.http.Server.Request) !?[]const u8 {
    var buffer: [16 << 10]u8 = undefined;
    const reader = try incoming.readerExpectContinue(&buffer);
    return reader.allocRemaining(arena, .limited(db_mod.attachments.max_size + 1)) catch |err| switch (err) {
        error.StreamTooLong => {
            _ = try reader.discardRemaining();
            return null;
        },
        else => return err,
    };
}

// ---- Access ----

/// The reply to a request that may not go on, or that only sets the cookie.
fn checkAccess(arena: Allocator, request: Request, state: web.State) !?Reply {
    if (!isOwnHost(request.host, state.port)) {
        return try apiRefusal(arena, .forbidden, "forbidden_origin", "open lh serve at 127.0.0.1 or localhost");
    }
    const path = request.path();
    const auth_prefix = "/auth/";
    if (request.isRead() and std.mem.startsWith(u8, path, auth_prefix)) {
        return try logIn(arena, path[auth_prefix.len..], request.query(), state);
    }
    if (state.auth and !hasToken(request.cookie, state)) {
        if (std.mem.startsWith(u8, path, "/api/")) {
            return try apiRefusal(arena, .unauthorized, "unauthorized", "open the URL that lh serve printed");
        }
        return .{ .status = .unauthorized, .content_type = "text/html; charset=utf-8", .body = log_in_page };
    }
    if (!request.isRead() and !isOwnPage(request, state.port)) {
        return try apiRefusal(arena, .forbidden, "forbidden_origin", "the request did not come from a page of this lh serve");
    }
    return null;
}

const log_in_page = "<!DOCTYPE html><meta charset=\"utf-8\"><title>LH</title>" ++
    "<p>Open the URL that <code>lh serve</code> printed, or run <code>lh status --web</code>.</p>\n";

/// "/auth/<token>?next=/3" sets the cookie and goes to the page.
fn logIn(arena: Allocator, token: []const u8, query: Query, state: web.State) !Reply {
    const not_found: Reply = .{ .status = .not_found, .content_type = "text/plain; charset=utf-8", .body = "Not found\n" };
    if (state.auth and !isSame(token, state.token)) return not_found;
    const next = try refs.decode(arena, query.find("next") orelse "/") orelse return not_found;
    if (!isLocalPath(next)) return not_found;
    var name_buffer: [16]u8 = undefined;
    const cookie = try std.fmt.allocPrint(arena, "{s}={s}; Path=/; HttpOnly; SameSite=Strict", .{ state.cookieName(&name_buffer), state.token });
    return redirect(arena, next, if (state.auth) cookie else null);
}

fn redirect(arena: Allocator, path: []const u8, cookie: ?[]const u8) !Reply {
    var headers: std.ArrayList(Header) = .empty;
    try headers.append(arena, .{ .name = "location", .value = path });
    if (cookie) |value| try headers.append(arena, .{ .name = "set-cookie", .value = value });
    return .{ .status = .see_other, .content_type = "text/plain; charset=utf-8", .headers = headers.items };
}

fn apiRefusal(arena: Allocator, status: Status, code: []const u8, message: []const u8) !Reply {
    const refusal = try router.refusal(arena, status, code, message);
    return .{ .status = refusal.status, .body = refusal.body };
}

/// Whether it is "127.0.0.1:<port>" or "localhost:<port>".
fn isOwnHost(host: []const u8, port: u16) bool {
    const colon = std.mem.findScalarLast(u8, host, ':') orelse return false;
    const name = host[0..colon];
    if (!std.mem.eql(u8, name, "127.0.0.1") and !std.ascii.eqlIgnoreCase(name, "localhost")) return false;
    return (std.fmt.parseInt(u16, host[colon + 1 ..], 10) catch return false) == port;
}

fn isOwnPage(request: Request, port: u16) bool {
    if (request.fetch_site.len > 0 and !std.mem.eql(u8, request.fetch_site, "same-origin")) return false;
    const scheme = "http://";
    return std.mem.startsWith(u8, request.origin, scheme) and isOwnHost(request.origin[scheme.len..], port);
}

fn hasToken(cookie: []const u8, state: web.State) bool {
    var name_buffer: [16]u8 = undefined;
    const name = state.cookieName(&name_buffer);
    var pairs = std.mem.splitScalar(u8, cookie, ';');
    while (pairs.next()) |padded| {
        const pair = std.mem.trim(u8, padded, " ");
        const equals = std.mem.findScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..equals], name) and isSame(pair[equals + 1 ..], state.token)) return true;
    }
    return false;
}

/// Compares every byte, so the time taken does not tell how much matched.
fn isSame(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var difference: u8 = 0;
    for (a, b) |x, y| difference |= x ^ y;
    return difference == 0;
}

/// Not "//host", and nothing that breaks the header.
fn isLocalPath(path: []const u8) bool {
    if (path.len == 0 or path[0] != '/' or std.mem.startsWith(u8, path, "//")) return false;
    for (path) |c| if (c == '\\' or c <= ' ' or c == 0x7f) return false;
    return true;
}

// ---- Pages ----

const page: Reply = .{
    .content_type = "text/html; charset=utf-8",
    .body = @embedFile("index.html"),
    .headers = &.{.{
        .name = "content-security-policy",
        .value = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; " ++
            "img-src 'self' blob: data:; media-src 'self' blob:; connect-src 'self'; frame-src 'self'; " ++
            "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    }},
};

fn assetOf(path: []const u8) ?Reply {
    if (std.mem.eql(u8, path, "/app.js")) return .{ .content_type = "text/javascript; charset=utf-8", .body = @embedFile("app.js") };
    if (std.mem.eql(u8, path, "/app.css")) return .{ .content_type = "text/css; charset=utf-8", .body = @embedFile("app.css") };
    return null;
}

/// Where a page of an older lh is now: "/issues/3" and "/reviews/2".
fn oldPage(app: *App, path: []const u8) !?[]const u8 {
    const slash = std.mem.findScalarLast(u8, path, '/') orelse return null;
    const number = std.fmt.parseInt(u32, path[slash + 1 ..], 10) catch return null;
    const id = if (std.mem.eql(u8, path[0..slash], "/issues"))
        number
    else if (std.mem.eql(u8, path[0..slash], "/reviews"))
        try db_mod.proposals.findByReview(&app.db, app.arena, number) orelse return null
    else
        return null;
    return try std.fmt.allocPrint(app.arena, "/{d}", .{id});
}

/// A value that changes when the pages may show something else.
fn readRevision(arena: Allocator, io: Io) ![]const u8 {
    var hash: std.hash.Wyhash = .init(0);
    for ([_][]const u8{ db_mod.db_path, db_mod.db_path ++ "-wal", config_mod.path, policy.path, patterns.path }) |path| {
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch continue;
        hash.update(std.mem.asBytes(&stat.mtime.nanoseconds));
        hash.update(std.mem.asBytes(&stat.size));
    }
    hash.update((try git.run(arena, io, &.{ "for-each-ref", "refs/heads" })).stdout);
    return std.fmt.allocPrint(arena, "{{\"revision\":\"{x}\"}}", .{hash.final()});
}

// ---- Attached files ----

/// The most that a range without an end gets; a player asks for the rest later.
const max_open_range = 4 << 20;

/// "/files/<id>/<name>"
fn sendFile(app: *App, request: Request) !Reply {
    var parts = std.mem.splitScalar(u8, request.path()["/files/".len..], '/');
    const id = std.fmt.parseInt(u32, parts.first(), 10) catch 0;
    const attachment = db_mod.attachments.get(&app.db, app.arena, id) catch |err| switch (err) {
        error.NotFound => return apiRefusal(app.arena, .not_found, "not_found", app.db.refusal),
        else => return err,
    };
    const size = attachment.size;

    var headers: std.ArrayList(Header) = .empty;
    try headers.append(app.arena, .{ .name = "accept-ranges", .value = "bytes" });
    // A sandbox keeps the PDF viewer of browsers from working.
    if (!std.mem.eql(u8, attachment.media_type, "application/pdf")) {
        try headers.append(app.arena, .{ .name = "content-security-policy", .value = "sandbox" });
    }
    if (request.query().has("download")) try headers.append(app.arena, .{ .name = "content-disposition", .value = "attachment" });

    var range: Range = .{ .start = 0, .end = size };
    var status: Status = .ok;
    if (request.range.len > 0) {
        if (parseRange(request.range, size)) |wanted| {
            range = wanted;
            status = .partial_content;
            const text = try std.fmt.allocPrint(app.arena, "bytes {d}-{d}/{d}", .{ range.start, range.end - 1, size });
            try headers.append(app.arena, .{ .name = "content-range", .value = text });
        }
    }
    const is_text = std.mem.startsWith(u8, attachment.media_type, "text/");
    return .{
        .status = status,
        .content_type = if (is_text) try std.fmt.allocPrint(app.arena, "{s}; charset=utf-8", .{attachment.media_type}) else attachment.media_type,
        .file = .{ .attachment = attachment, .range = range },
        .headers = headers.items,
    };
}

/// Null for what cannot be answered with one part: the whole file is sent then.
fn parseRange(text: []const u8, size: u64) ?Range {
    const unit = "bytes=";
    if (!std.mem.startsWith(u8, text, unit)) return null;
    const dash = std.mem.findScalar(u8, text, '-') orelse return null;
    const first = text[unit.len..dash];
    const last = text[dash + 1 ..];
    if (first.len == 0) {
        const count = std.fmt.parseInt(u64, last, 10) catch return null;
        return if (count == 0 or size == 0) null else .{ .start = size - @min(count, size), .end = size };
    }
    const start = std.fmt.parseInt(u64, first, 10) catch return null;
    if (start >= size) return null;
    if (last.len == 0) return .{ .start = start, .end = @min(size, start + max_open_range) };
    const end = std.fmt.parseInt(u64, last, 10) catch return null;
    return if (end < start) null else .{ .start = start, .end = @min(size, end +| 1) };
}

const testing = std.testing;

test checkAccess {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const state: web.State = .{ .port = 4000, .token = "abc", .auth = true };
    const host = "127.0.0.1:4000";
    const cookie = "x=1; lh_4000=abc";
    const origin = "http://127.0.0.1:4000";

    const cases = [_]struct { Request, ?Status }{
        .{ .{ .method = .GET, .target = "/3", .host = host, .cookie = cookie }, null },
        .{ .{ .method = .GET, .target = "/3", .host = "evil.example:4000", .cookie = cookie }, .forbidden },
        .{ .{ .method = .GET, .target = "/3", .host = "127.0.0.1:4001", .cookie = cookie }, .forbidden },
        .{ .{ .method = .GET, .target = "/3", .host = host }, .unauthorized },
        .{ .{ .method = .GET, .target = "/api/items", .host = host, .cookie = "lh_4001=abc" }, .unauthorized },
        .{ .{ .method = .GET, .target = "/auth/abc?next=%2F3", .host = host }, .see_other },
        .{ .{ .method = .GET, .target = "/auth/abd", .host = host }, .not_found },
        .{ .{ .method = .GET, .target = "/auth/abc?next=//evil.example", .host = host }, .not_found },
        .{ .{ .method = .POST, .target = "/api/items/1/ask", .host = host, .cookie = cookie, .origin = origin }, null },
        .{ .{ .method = .POST, .target = "/api/items/1/ask", .host = host, .cookie = cookie }, .forbidden },
        .{ .{ .method = .POST, .target = "/api/items/1/ask", .host = host, .origin = origin }, .unauthorized },
        .{ .{ .method = .DELETE, .target = "/api/items/1", .host = host, .cookie = cookie, .origin = "http://evil.example" }, .forbidden },
        .{ .{ .method = .DELETE, .target = "/api/items/1", .host = host, .cookie = cookie, .origin = origin, .fetch_site = "cross-site" }, .forbidden },
    };
    for (cases) |case| {
        const reply = try checkAccess(arena, case[0], state);
        try testing.expectEqual(case[1], if (reply) |found| found.status else null);
    }
    const log_in = try checkAccess(arena, .{ .method = .GET, .target = "/auth/abc?next=%2F3", .host = host }, state) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("/3", log_in.headers[0].value);
    try testing.expectEqualStrings("lh_4000=abc; Path=/; HttpOnly; SameSite=Strict", log_in.headers[1].value);

    const open: web.State = .{ .port = 4000, .token = "abc", .auth = false };
    try testing.expectEqual(null, try checkAccess(arena, .{ .method = .GET, .target = "/3", .host = "LocalHost:4000" }, open));
}

test parseRange {
    try testing.expectEqualDeep(Range{ .start = 0, .end = 2 }, parseRange("bytes=0-1", 10));
    try testing.expectEqualDeep(Range{ .start = 5, .end = 10 }, parseRange("bytes=5-", 10));
    try testing.expectEqualDeep(Range{ .start = 7, .end = 10 }, parseRange("bytes=-3", 10));
    try testing.expectEqualDeep(Range{ .start = 8, .end = 10 }, parseRange("bytes=8-99", 10));
    try testing.expectEqual(null, parseRange("bytes=10-", 10));
    try testing.expectEqual(null, parseRange("bytes=0-1,3-4", 10));
}
