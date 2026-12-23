//! `lh serve`: the web pages and their API, for every registered project.
//!
//! Listens on 127.0.0.1 only, and answers only requests whose Host is 127.0.0.1 or
//! localhost with its port, which keeps out web pages that point their own host
//! name at 127.0.0.1. Requests need a cookie holding a random token, kept in
//! $XDG_STATE_HOME/localhub/serve, so other users of the machine cannot read the data;
//! "/auth/<token>" sets it. `--no-auth` drops the token. What changes data must
//! come from a page of this server.
//!
//! A request about a project goes into the project's folder: requests are
//! answered one at a time.

const std = @import("std");
const Io = std.Io;
const activity = @import("../lib/activity.zig");
const app_mod = @import("../lib/app.zig");
const cleaning = @import("../lib/cleaning.zig");
const cli = @import("../lib/cli.zig");
const config_mod = @import("../lib/config.zig");
const Context = @import("../api/context.zig").Context;
const date = @import("../lib/date.zig");
const db_mod = @import("../lib/db.zig");
const disk_usage = @import("../lib/disk_usage.zig");
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const global_api = @import("../api/global.zig");
const global_config = @import("../lib/global_config.zig");
const GitCache = @import("../lib/git_cache.zig").GitCache;
const migrate = @import("../lib/migrate.zig");
const paths = @import("../lib/paths.zig");
const patterns = @import("../lib/patterns.zig");
const policy = @import("../lib/policy.zig");
const Query = @import("../api/query.zig").Query;
const refs = @import("../lib/refs.zig");
const repository = @import("../api/repository.zig");
const json = @import("../lib/json.zig");
const media_types = @import("../lib/media_types.zig");
const router = @import("../api/router.zig");
const desk = @import("../lib/desk.zig");
const desk_api = @import("../api/desk.zig");
const self_update = @import("../lib/self_update.zig");
const templates = @import("../lib/templates.zig");
const version = @import("build_options").version;
const triggering = @import("../lib/triggering.zig");
const watching = @import("../lib/watch.zig");
const web = @import("../lib/web.zig");

const Allocator = std.mem.Allocator;
const App = app_mod.App;
const Header = std.http.Header;
const Range = db_mod.attachments.Range;
const Status = std.http.Status;

const syntax = "lh serve [--port <n>] [--no-open] [--no-auth] [--quiet | --verbose]";

/// Which requests get a line: `--quiet` none, `--verbose` reads too.
const Printing = enum { none, changes, all };
/// How long it waits after a change for more, to look once at all of them.
const settle_ms = 200;
/// How often it looks with no change, in case it missed one.
const full_look_ms = 60 * 1000;
/// How often it looks at what it cannot watch.
const poll_ms = 2 * 1000;

pub const usage =
    \\Usage: lh serve [--port <n>] [--no-open] [--no-auth] [--quiet | --verbose]
    \\
    \\Show the issues and proposals of every registered project in the browser,
    \\and change them there. `lh init` and `lh update` register a project. The
    \\pages follow changes made elsewhere. While it runs, it starts the triggers
    \\when proposals get new commits (`lh trigger`). Stop with Ctrl-C.
    \\
    \\It opens the overview of the project it is started in (or of `lh --root`),
    \\else the dashboard of all projects. If it runs already, it opens that page
    \\there.
    \\
    \\Only this machine can connect (127.0.0.1). The URL it prints sets a cookie
    \\with a random token; pages need it, so other users of the machine cannot
    \\read them.
    \\
    \\It prints a line for each request that changes something or fails: time,
    \\method, path, status and time taken, as in
    \\`16:05:12 PUT /api/projects/x/items/12/state 200 8ms`. Reads that succeed
    \\are printed only with `--verbose`; no body, cookie or token is. The
    \\Activity pages show the newest 1000 changes and failures, until it stops.
    \\
    \\  --port <n>  Port to listen on this time (default: `port` of the global
    \\              config, 10641; another free one if that is taken, unless
    \\              `strict_port` is true)
    \\  --no-open   Do not open the browser
    \\  --no-auth   Ask for no token: any user of this machine can read the pages
    \\              and change the data
    \\  --quiet     Print no lines; the Activity pages still show them
    \\  --verbose   Print a line for reads that succeed too
    \\
;

pub fn run(init: std.process.Init, args: []const [:0]const u8) !void {
    const io = init.io;
    var port_arg: ?u16 = null;
    var opens_browser = true;
    var auth = true;
    var printing: Printing = .changes;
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
        } else if (std.mem.eql(u8, args[i], "--quiet")) {
            if (printing == .all) cli.fail(io, "--quiet and --verbose do not go together", .{});
            printing = .none;
        } else if (std.mem.eql(u8, args[i], "--verbose")) {
            if (printing == .none) cli.fail(io, "--quiet and --verbose do not go together", .{});
            printing = .all;
        } else cli.fail(io, "unknown argument: {s} (usage: " ++ syntax ++ ")", .{args[i]});
    }

    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const dirs = try global_config.Dirs.fromEnviron(arena, init.environ_map);
    const config = global_config.read(arena, io, dirs) catch |err| switch (err) {
        error.InvalidConfig => cli.fail(io, "{s} is not valid: fix or delete it", .{try dirs.configPath(arena)}),
        else => return err,
    };

    const target = try targetPage(arena, io, config);
    const previous = try web.readState(arena, io, dirs);
    if (previous) |last| if (web.isServing(io, last)) {
        const url = try last.url(arena, target);
        try cli.print(io, "lh serve is already running: {s}\n", .{url});
        if (opens_browser and !web.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});
        return;
    };
    var listener = try listen(io, port_arg orelse config.port, port_arg != null or config.strict_port);
    defer listener.deinit(io);
    var server: Server = .{
        .gpa = init.gpa,
        .io = io,
        .dirs = dirs,
        .state = .{
            .port = listener.socket.address.getPort(),
            .token = if (previous) |last| last.token else try newToken(arena, io),
            .auth = auth,
        },
        .activity = try .init(arena, activity.capacity),
        .printing = printing,
        .user_name = try app_mod.findUserName(arena, io, init.environ_map.get("HOME")),
        .environ = init.environ_map,
        .exe_path = try std.process.executablePathAlloc(io, arena),
        .start_dir = try std.process.currentPathAlloc(io, arena),
    };
    defer server.deinit();
    try web.writeState(arena, io, dirs, server.state);

    const url = try server.state.url(arena, target);
    try cli.print(io, "Serving {s}  (Ctrl-C to stop)\n", .{url});
    if (!auth) cli.warn(io, "--no-auth: every user of this machine can read and change the data", .{});
    if (opens_browser and !web.openInBrowser(arena, io, url)) cli.warn(io, "could not open a browser; open the URL above", .{});

    var connections: Io.Group = .init;
    defer connections.cancel(io);
    connections.concurrent(io, Server.watch, .{&server}) catch cli.warn(io, "triggers will not run on new commits", .{});
    while (true) {
        const connection = listener.accept(io) catch |err| switch (err) {
            error.Canceled => return,
            else => continue,
        };
        // A browser keeps spare connections open, which must not stop the others.
        connections.concurrent(io, Server.handle, .{ &server, connection }) catch try server.handle(connection);
    }
}

/// The Overview of the project lh was started in (or the --root one), else the dashboard.
fn targetPage(arena: Allocator, io: Io, config: global_config.Config) ![]const u8 {
    const root = try paths.findProjectRoot(arena, io) orelse return "/";
    const real = try Io.Dir.cwd().realPathFileAlloc(io, root, arena);
    const index = config.findByPath(real) orelse {
        cli.warn(io, "this project is not registered: run `lh update` in it to show it in lh serve", .{});
        return "/";
    };
    return std.fmt.allocPrint(arena, "/projects/{s}/", .{try global_config.urlName(arena, config.projects[index].name)});
}

/// Listens on `port`; if it is taken, on a free port unless `is_strict`.
fn listen(io: Io, port: u16, is_strict: bool) !Io.net.Server {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    if (address.listen(io, .{ .reuse_address = true })) |listener| return listener else |err| {
        if (is_strict) cli.fail(io, "cannot listen on 127.0.0.1:{d}: {t}", .{ port, err });
    }
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const listener = try any.listen(io, .{ .reuse_address = true });
    cli.warn(io, "port {d} is taken; using {d}", .{ port, listener.socket.address.getPort() });
    return listener;
}

fn newToken(arena: Allocator, io: Io) ![]const u8 {
    var bytes: [16]u8 = undefined;
    try io.randomSecure(&bytes);
    return std.fmt.allocPrint(arena, "{x}", .{&bytes});
}

// ---- Connections ----

const Request = struct {
    method: std.http.Method,
    /// "/api/projects/x/items?kind=issue"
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
    file: ?struct { attachment: db_mod.attachments.Attachment, range: Range, db_path: []const u8 } = null,
    /// The root of a project whose .localhub/ is measured for `body`, without
    /// the lock: walking a big one takes a while, and reads only files.
    size_of: ?[]const u8 = null,
    /// What is cleaned for `body`, without the lock of lh serve: the plan holds
    /// the project's lock, and cleaning a big worktree takes a while.
    clean: ?cleaning.Plan = null,
    headers: []const Header = &.{},
};

/// "/projects/x/issues/3" is "x" and "/issues/3".
const ProjectPath = struct {
    url_name: []const u8,
    /// "" or "/..."
    rest: []const u8,

    fn of(path: []const u8, prefix: []const u8) ?ProjectPath {
        if (!std.mem.startsWith(u8, path, prefix)) return null;
        const tail = path[prefix.len..];
        const slash = std.mem.findScalar(u8, tail, '/') orelse tail.len;
        if (slash == 0) return null;
        return .{ .url_name = tail[0..slash], .rest = tail[slash..] };
    }
};

/// Why a project cannot be opened, as the dashboard says it.
fn problemOf(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "its folder is not found",
        error.NotProject => "its folder has no .localhub/",
        error.DataInFiles => "its issues are still in files: run `lh update` in it",
        error.NewerDatabase => "a newer lh wrote its data: update lh",
        else => @errorName(err),
    };
}

const Server = struct {
    gpa: Allocator,
    io: Io,
    dirs: global_config.Dirs,
    state: web.State,
    /// The newest requests that change something or fail, for the Activity pages.
    activity: activity.Log,
    printing: Printing,
    user_name: []const u8,
    /// Results of git, one cache per project: a commit is only found in its repository.
    caches: std.StringHashMapUnmanaged(GitCache) = .empty,
    /// Held while a request is answered, but not while it is read or the reply is sent.
    mutex: Io.Mutex = .init,
    /// What commands run with.
    environ: *const std.process.Environ.Map,
    /// What /api/revision answers, made anew by `look`.
    revision: u64 = 0,
    /// Where this lh was when it started. Installing lh again puts a new one there.
    exe_path: []const u8,
    /// The folder it was started in; requests go into project folders.
    start_dir: []const u8,
    /// Set by `POST /api/update`: after its reply, lh serve starts again with the lh at `exe_path`.
    restarts: bool = false,

    fn deinit(server: *Server) void {
        var caches = server.caches.iterator();
        while (caches.next()) |entry| {
            entry.value_ptr.deinit();
            server.gpa.free(entry.key_ptr.*);
        }
        server.caches.deinit(server.gpa);
    }

    fn cacheOf(server: *Server, root: []const u8) !*GitCache {
        const found = try server.caches.getOrPut(server.gpa, root);
        if (!found.found_existing) {
            found.key_ptr.* = server.gpa.dupe(u8, root) catch |err| {
                server.caches.removeByPtr(found.key_ptr);
                return err;
            };
            found.value_ptr.* = .init(server.gpa);
        }
        return found.value_ptr;
    }

    /// Looks at the projects when their files change, and now and then, until it
    /// is cancelled. A change of a project's data makes the revision anew; a change
    /// of its branches also starts their triggers. Only the project that changed is
    /// looked at, except in a full look: at the start, when the global config
    /// changes, and every `full_look_ms`.
    fn watch(server: *Server) Io.Cancelable!void {
        const io = server.io;
        var watcher_state: ?watching.Watcher = watching.Watcher.init(server.gpa) catch null;
        defer if (watcher_state) |*found| found.deinit();
        const watcher: ?*watching.Watcher = if (watcher_state) |*found| found else null;
        // Lives until the next full look.
        var kept_state: std.heap.ArenaAllocator = .init(server.gpa);
        defer kept_state.deinit();
        var round_state: std.heap.ArenaAllocator = .init(server.gpa);
        defer round_state.deinit();
        var looked: []Looked = &.{};
        var changed: []bool = &.{};
        var config_hash: u64 = 0;
        var last_full: i64 = 0;
        var is_full = true;
        while (true) {
            _ = round_state.reset(.retain_capacity);
            const round = round_state.allocator();
            const now = Io.Clock.awake.now(io).toMilliseconds();
            const new_config_hash = server.configHash(round);
            if (is_full or new_config_hash != config_hash or now - last_full >= full_look_ms) {
                last_full = now;
                config_hash = new_config_hash;
                _ = kept_state.reset(.retain_capacity);
                const kept = kept_state.allocator();
                looked = try server.lookAtAll(kept, round, watcher);
                changed = kept.alloc(bool, 1 + 2 * looked.len) catch &.{};
            } else for (looked, 0..) |*project, index| {
                const is_polled = !project.is_watched;
                if (is_polled or isMarked(changed, refsTag(index))) try server.lookAtBranches(kept_state.allocator(), round, watcher, project, index);
                if (is_polled or isMarked(changed, dataTag(index))) project.data_hash = dataHash(round, io, project.project.path);
            }
            try server.setRevision(config_hash, looked);

            const is_polling = for (looked) |project| {
                if (!project.is_watched) break true;
            } else false;
            const timeout: u32 = if (is_polling or watcher == null) poll_ms else @intCast(@max(0, full_look_ms - (now - last_full)));
            @memset(changed, false);
            is_full = false;
            const active = watcher orelse {
                try io.sleep(.fromMilliseconds(timeout), .awake);
                continue;
            };
            if (!active.wait(timeout, changed)) continue;
            try io.sleep(.fromMilliseconds(settle_ms), .awake);
            _ = active.wait(0, changed);
            is_full = isMarked(changed, config_tag);
        }
    }

    /// Watches everything again, starts the triggers of the branches that moved in
    /// every project, and hashes what each project is now.
    fn lookAtAll(server: *Server, kept: Allocator, round: Allocator, watcher: ?*watching.Watcher) Io.Cancelable![]Looked {
        const io = server.io;
        if (watcher) |found| found.clear() catch {};
        if (server.dirs.configPath(round)) |config_path| {
            _ = watchAll(watcher, &.{ config_path, std.fs.path.dirname(config_path) orelse "." }, config_tag);
        } else |_| {}
        const config = server.readConfig(kept) catch return &.{};
        const looked = kept.alloc(Looked, config.projects.len) catch return &.{};
        for (config.projects, looked, 0..) |project, *entry, index| {
            entry.* = .{ .project = project };
            const is_data_watched = watchAll(watcher, dataPaths(round, project.path) catch &.{}, dataTag(index));
            entry.heads = headsOf(kept, io, project.path) catch null;
            const is_heads_watched = if (entry.heads) |heads| watchBranches(kept, io, watcher, entry, heads, refsTag(index)) else false;
            entry.is_watched = is_data_watched and is_heads_watched;
            try server.startTriggers(round, project);
            entry.data_hash = dataHash(round, io, project.path);
            entry.refs_hash = refsHash(round, io, project.path);
        }
        return looked;
    }

    /// Starts the triggers of the branches that moved, and watches new folders of branches.
    fn lookAtBranches(server: *Server, kept: Allocator, round: Allocator, watcher: ?*watching.Watcher, project: *Looked, index: usize) Io.Cancelable!void {
        if (project.heads) |heads| {
            if (project.is_watched) _ = watchBranches(kept, server.io, watcher, project, heads, refsTag(index));
        }
        try server.startTriggers(round, project.project);
        project.refs_hash = refsHash(round, server.io, project.project.path);
    }

    fn configHash(server: *Server, round: Allocator) u64 {
        var hash: std.hash.Wyhash = .init(0);
        if (server.dirs.configPath(round)) |config_path| hashStat(&hash, server.io, config_path) else |_| {}
        return hash.final();
    }

    fn setRevision(server: *Server, config_hash: u64, looked: []const Looked) Io.Cancelable!void {
        var hash: std.hash.Wyhash = .init(config_hash);
        for (looked) |project| {
            hash.update(project.project.path);
            hash.update(std.mem.asBytes(&project.data_hash));
            hash.update(std.mem.asBytes(&project.refs_hash));
        }
        try server.mutex.lock(server.io);
        defer server.mutex.unlock(server.io);
        server.revision = hash.final();
    }

    /// Of the branches that moved in a project. Holds the lock, as it goes into the
    /// project's folder.
    fn startTriggers(server: *Server, arena: Allocator, project: global_config.Project) Io.Cancelable!void {
        try server.mutex.lock(server.io);
        defer server.mutex.unlock(server.io);
        const at = date.utcNow(server.io);
        var app = server.openProject(arena, &at, project) catch return;
        defer app.close();
        triggering.watchBranches(&app) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => std.log.warn("triggers of new commits in {s}: {s}", .{ project.name, app.db.explain(err) orelse @errorName(err) }),
        };
    }

    fn openApp(server: *Server, arena: Allocator, at: *const [20]u8) !App {
        const by: db_mod.By = .{ .author = .{ .kind = .human, .name = server.user_name }, .at = at };
        var app = try App.open(server.gpa, arena, server.io, by);
        app.environ = server.environ;
        return app;
    }

    /// Goes into the project's folder and opens its data.
    fn openProject(server: *Server, arena: Allocator, at: *const [20]u8, project: global_config.Project) !App {
        try paths.enter(server.io, project.path);
        if (!files.exists(server.io, paths.localhub_dir)) return error.NotProject;
        if (migrate.isNeeded(server.io)) return error.DataInFiles;
        var app = try server.openApp(arena, at);
        app.base = try std.fmt.allocPrint(arena, "/projects/{s}", .{try global_config.urlName(arena, project.name)});
        return app;
    }

    fn readConfig(server: *Server, arena: Allocator) !global_config.Config {
        return global_config.read(arena, server.io, server.dirs);
    }

    /// Answers one request and closes the connection.
    fn handle(server: *Server, connection: Io.net.Stream) Io.Cancelable!void {
        server.answer(connection) catch |err| switch (err) {
            error.Canceled => {
                connection.close(server.io);
                return error.Canceled;
            },
            // The browser went away.
            else => {},
        };
        connection.close(server.io);
        if (server.restarts) server.restart();
    }

    /// Becomes `lh serve` of the lh at `exe_path`, on the same port and with the
    /// same token, which it reads from the state file. Returns only if it cannot.
    fn restart(server: *Server) void {
        server.restarts = false;
        var port_buffer: [5]u8 = undefined;
        const port = std.fmt.bufPrint(&port_buffer, "{d}", .{server.state.port}) catch unreachable;
        var argv_buffer: [7][]const u8 = .{ server.exe_path, "serve", "--port", port, "--no-open", "", "" };
        var argc: usize = 5;
        if (!server.state.auth) {
            argv_buffer[argc] = "--no-auth";
            argc += 1;
        }
        const printing: ?[]const u8 = switch (server.printing) {
            .none => "--quiet",
            .changes => null,
            .all => "--verbose",
        };
        if (printing) |flag| {
            argv_buffer[argc] = flag;
            argc += 1;
        }
        const err = std.process.replace(server.io, .{ .argv = argv_buffer[0..argc], .cwd = .{ .path = server.start_dir } });
        cli.warn(server.io, "could not start lh serve again: {t}", .{err});
    }

    /// Keeps the entry of a request, if it has one, and prints its line in one
    /// write: requests are answered concurrently.
    fn log(server: *Server, request: Request, status: Status, started: i64) void {
        const is_logged = activity.isLogged(request.method, status);
        if (!is_logged and server.printing != .all) return;
        const ms = Io.Clock.awake.now(server.io).toMilliseconds() - started;
        const entry: activity.Entry = .init(Io.Clock.real.now(server.io).toSeconds(), request.method, request.path(), status, ms);
        if (is_logged) server.activity.add(server.io, entry);
        if (server.printing == .none) return;
        const local = date.timestamp(server.gpa, server.io);
        var buffer: [512]u8 = undefined;
        cli.write(server.io, entry.line(&buffer, local[11..])) catch {};
    }

    fn answer(server: *Server, connection: Io.net.Stream) !void {
        var read_buffer: [16 << 10]u8 = undefined;
        var write_buffer: [16 << 10]u8 = undefined;
        var reader = connection.reader(server.io, &read_buffer);
        var writer = connection.writer(server.io, &write_buffer);
        var http: std.http.Server = .init(&reader.interface, &writer.interface);
        var incoming = try http.receiveHead();
        const started = Io.Clock.awake.now(server.io).toMilliseconds();

        var arena_state: std.heap.ArenaAllocator = .init(server.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var request = try readHead(arena, &incoming);
        var reply = try checkAccess(arena, request, server.state) orelse blk: {
            if (incoming.head.method.requestHasBody()) {
                request.body = try readBody(arena, &incoming) orelse
                    break :blk try apiRefusal(arena, .payload_too_large, "file_too_large", "a file can be 100 MB at most");
            }
            try server.mutex.lock(server.io);
            defer server.mutex.unlock(server.io);
            break :blk try server.replyTo(arena, request);
        };
        defer server.log(request, reply.status, started);
        if (reply.size_of) |root| reply.body = try json.text(arena, disk_usage.ofProject(arena, server.io, root));
        if (reply.clean) |*plan| {
            defer plan.release();
            reply.body = try json.text(arena, try cleaning.run(arena, server.io, plan.*));
        }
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

        // By its whole path: another request may be in another project by now.
        var db: db_mod.Db = try .open(server.gpa, file.db_path);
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
        if (std.mem.eql(u8, path, "/api/revision")) return .{ .body = try server.readRevision(arena) };
        if (std.mem.startsWith(u8, path, "/api/")) return server.replyToApi(arena, request);
        if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "this page can only be read");
        for ([_][]const u8{ "/", "/settings", "/activity" }) |global| if (std.mem.eql(u8, path, global)) return page;
        const at = ProjectPath.of(path, "/projects/") orelse return redirect(arena, "/", null);
        const item_page = ItemPage.of(at.rest);
        if (!std.mem.startsWith(u8, at.rest, "/files/") and item_page == null) return page;

        const config = server.readConfig(arena) catch return page;
        const index = config.findByUrlName(at.url_name) orelse return page;
        const time = date.utcNow(server.io);
        var app = server.openProject(arena, &time, config.projects[index]) catch return page;
        defer app.close();
        if (std.mem.startsWith(u8, at.rest, "/files/")) return sendFile(&app, request, at.rest, config.projects[index].path);
        const new = try (item_page orelse return page).canonical(&app) orelse return page;
        return redirect(arena, try std.mem.concat(arena, u8, &.{ app.base, new, request.target[path.len..] }), null);
    }

    fn replyToApi(server: *Server, arena: Allocator, request: Request) !Reply {
        const path = request.path();
        if (std.mem.eql(u8, path, "/api/projects")) {
            if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "projects can only be read");
            return server.listProjects(arena);
        }
        if (std.mem.eql(u8, path, "/api/global-settings")) {
            const result = switch (request.method) {
                .GET, .HEAD => try global_api.viewSettings(arena, server.readConfig(arena) catch |err| return configRefusal(arena, err), server.dirs),
                .PATCH => try global_api.changeSettings(arena, server.io, server.dirs, request.body),
                else => return apiRefusal(arena, .method_not_allowed, "invalid_request", "use GET or PATCH"),
            };
            return .{ .status = result.status, .body = result.body };
        }
        if (std.mem.eql(u8, path, "/api/activity")) return server.listActivity(arena, request, null);
        if (std.mem.eql(u8, path, "/api/update")) {
            return switch (request.method) {
                .GET, .HEAD => server.viewUpdate(arena),
                .POST => server.update(arena, request.body),
                else => apiRefusal(arena, .method_not_allowed, "invalid_request", "use GET or POST"),
            };
        }
        const at = ProjectPath.of(path, "/api/projects/") orelse
            return apiRefusal(arena, .not_found, "not_found", "there is no such API");
        if (std.mem.eql(u8, at.rest, "/registration")) {
            const result = switch (request.method) {
                .PATCH => try global_api.changeRegistration(arena, server.io, server.dirs, at.url_name, request.body),
                .DELETE => try global_api.removeRegistration(arena, server.io, server.dirs, at.url_name) orelse return server.listProjects(arena),
                else => return apiRefusal(arena, .method_not_allowed, "invalid_request", "use PATCH or DELETE"),
            };
            return .{ .status = result.status, .body = result.body };
        }
        if (std.mem.eql(u8, at.rest, "/activity")) return server.listActivity(arena, request, at.url_name);
        if (std.mem.eql(u8, at.rest, "/size")) {
            if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "the size can only be read");
            const config = server.readConfig(arena) catch |err| return configRefusal(arena, err);
            const index = config.findByUrlName(at.url_name) orelse return noProject(arena, at.url_name);
            return .{ .size_of = config.projects[index].path };
        }

        const config = server.readConfig(arena) catch |err| return configRefusal(arena, err);
        const index = config.findByUrlName(at.url_name) orelse return noProject(arena, at.url_name);
        const project = config.projects[index];
        const time = date.utcNow(server.io);
        var app = server.openProject(arena, &time, project) catch |err|
            return apiRefusal(arena, .conflict, "project_unavailable", problemOf(err));
        defer app.close();
        if (std.mem.eql(u8, at.rest, "/clean")) {
            if (request.method != .POST) return apiRefusal(arena, .method_not_allowed, "invalid_request", "use POST");
            const body = std.json.parseFromSliceLeaky(cleaning.Body, arena, request.body, .{ .ignore_unknown_fields = true }) catch
                return apiRefusal(arena, .bad_request, "invalid_request", "invalid body");
            return .{ .clean = cleaning.plan(&app, body.cache) catch |err|
                return apiRefusal(arena, .internal_server_error, "internal_error", app.db.explain(err) orelse @errorName(err)) };
        }
        if (std.mem.eql(u8, at.rest, "/desk/raw")) return sendDeskFile(&app, request);
        const context: Context = .{ .app = &app, .cache = try server.cacheOf(project.path) };
        if (std.mem.eql(u8, at.rest, "/raw")) return sendRawFile(context, request);
        const result = try router.answer(context, .{
            .method = request.method,
            .path = try std.mem.concat(arena, u8, &.{ "/api", at.rest }),
            .query = request.query(),
            .body = request.body,
        });
        return .{ .status = result.status, .body = result.body };
    }

    /// GET /api/activity, or /api/projects/<name>/activity with `project`
    fn listActivity(server: *Server, arena: Allocator, request: Request, project: ?[]const u8) !Reply {
        if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "the activity can only be read");
        return .{ .body = try json.text(arena, .{ .entries = try server.activity.list(arena, server.io, project) }) };
    }

    /// GET /api/projects
    fn listProjects(server: *Server, arena: Allocator) !Reply {
        const config = server.readConfig(arena) catch |err| return configRefusal(arena, err);
        const time = date.utcNow(server.io);
        const list = try arena.alloc(global_api.Project, config.projects.len);
        for (config.projects, list) |project, *entry| {
            entry.* = try .of(arena, project);
            var app = server.openProject(arena, &time, project) catch |err| {
                entry.problem = problemOf(err);
                entry.is_missing = global_config.isMissing(server.io, project.path);
                continue;
            };
            defer app.close();
            const summary = db_mod.items.summary(&app.db, arena) catch |err| {
                entry.problem = problemOf(err);
                continue;
            };
            entry.* = entry.withSummary(app.config.repository_name, summary);
        }
        for (config.projects, list) |project, *entry| entry.version = self_update.projectVersion(arena, server.io, project.path);
        return .{ .body = try global_api.listProjects(arena, list) };
    }

    /// The installed version, what would get `lh update`, and whether lh serve
    /// starts again after it.
    const UpdatePlan = struct {
        installed: ?[]const u8,
        outdated: []const global_config.Project,
        restarts: bool,
    };

    fn planUpdate(server: *Server, arena: Allocator, config: global_config.Config) !UpdatePlan {
        const installed = self_update.installedVersion(arena, server.io, server.exe_path);
        return .{
            .installed = installed,
            .outdated = try self_update.outdated(arena, server.io, config.projects, installed orelse version),
            .restarts = self_update.restarts(version, installed),
        };
    }

    /// GET /api/update
    fn viewUpdate(server: *Server, arena: Allocator) !Reply {
        const config = server.readConfig(arena) catch |err| return configRefusal(arena, err);
        const plan = try server.planUpdate(arena, config);
        const names = try arena.alloc([]const u8, plan.outdated.len);
        for (plan.outdated, names) |project, *name| name.* = project.name;
        return .{ .body = try json.text(arena, .{
            .version = version,
            .installed_version = plan.installed,
            .path = server.exe_path,
            .outdated = names,
            .restarts = plan.restarts,
        }) };
    }

    /// POST /api/update {project?}: `lh update` in the outdated projects, or in
    /// the one, then lh serve again if the installed lh is newer, unless it
    /// failed in one.
    fn update(server: *Server, arena: Allocator, body: []const u8) !Reply {
        const url_name = global_api.updatedProject(arena, body) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return apiRefusal(arena, .bad_request, "invalid_request", "invalid body"),
        };
        const config = server.readConfig(arena) catch |err| return configRefusal(arena, err);
        if (url_name) |name| if (config.findByUrlName(name) == null) return noProject(arena, name);
        const plan = try server.planUpdate(arena, config);
        if (plan.installed == null) {
            const message = try std.fmt.allocPrint(arena, "cannot run the installed lh at {s}", .{server.exe_path});
            return apiRefusal(arena, .conflict, "lh_not_runnable", message);
        }
        const projects = try self_update.select(arena, plan.outdated, url_name);
        const failures = try self_update.updateAll(arena, server.io, server.exe_path, projects);
        server.restarts = plan.restarts and failures.len == 0;
        return .{ .body = try json.text(arena, .{ .restarts = server.restarts, .failures = failures }) };
    }

    /// A value that changes when the pages may show something else: in any project, or in the global config.
    fn readRevision(server: *Server, arena: Allocator) ![]const u8 {
        return std.fmt.allocPrint(arena, "{{\"revision\":\"{x}\"}}", .{server.revision});
    }
};

/// What a project was when the watcher last looked at it.
const Looked = struct {
    project: global_config.Project,
    /// The refs/heads folder of its git folder, which worktrees share.
    heads: ?[]const u8 = null,
    /// The folders under `heads` that are watched.
    branch_folders: std.StringHashMapUnmanaged(void) = .empty,
    /// False if the watcher cannot see all its changes: then it is looked at every `poll_ms`.
    is_watched: bool = false,
    data_hash: u64 = 0,
    refs_hash: u64 = 0,
};

/// What `Watcher.wait` marks: the global config, then the data and the branches
/// of each project.
const config_tag = 0;

fn dataTag(index: usize) u32 {
    return @intCast(1 + 2 * index);
}

fn refsTag(index: usize) u32 {
    return @intCast(2 + 2 * index);
}

fn isMarked(changed: []const bool, tag: usize) bool {
    return tag < changed.len and changed[tag];
}

const data_files = [_][]const u8{ db_mod.db_path, db_mod.db_path ++ "-wal", config_mod.path, policy.path, templates.fileOf(.proposal).path, patterns.path };

/// The data of a project that the pages show.
fn dataPaths(arena: Allocator, root: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ paths.localhub_dir, paths.localhub_dir ++ "/memory", templates.dir, desk.dir } ++ data_files) |path| {
        try list.append(arena, try std.fs.path.join(arena, &.{ root, path }));
    }
    return list.items;
}

fn headsOf(arena: Allocator, io: Io, root: []const u8) ![]const u8 {
    const result = try git.run(arena, io, &.{ "-C", root, "rev-parse", "--git-common-dir" });
    if (!result.success()) return error.NotRepository;
    const common = try std.fs.path.resolve(arena, &.{ root, std.mem.trimEnd(u8, result.stdout, "\n") });
    return std.fs.path.join(arena, &.{ common, "refs", "heads" });
}

/// Watches `heads`, the folders under it not watched yet, and the files git
/// also keeps branches in. False if it cannot watch one of them.
fn watchBranches(kept: Allocator, io: Io, watcher: ?*watching.Watcher, project: *Looked, heads: []const u8, tag: u32) bool {
    const found = watcher orelse return false;
    var is_all = true;
    const common = std.fs.path.dirname(std.fs.path.dirname(heads) orelse heads) orelse heads;
    var folders: std.ArrayList([]const u8) = .empty;
    if (project.branch_folders.count() == 0) {
        for ([_][]const u8{ "packed-refs", "reftable" }) |name| {
            folders.append(kept, std.fs.path.join(kept, &.{ common, name }) catch return false) catch return false;
        }
        folders.append(kept, heads) catch return false;
    }
    var dir = Io.Dir.cwd().openDir(io, heads, .{ .iterate = true }) catch return false;
    defer dir.close(io);
    var walker = dir.walk(kept) catch return false;
    defer walker.deinit();
    while (walker.next(io) catch return false) |entry| {
        if (entry.kind != .directory) continue;
        const path = std.fs.path.join(kept, &.{ heads, entry.path }) catch return false;
        if (!project.branch_folders.contains(path)) folders.append(kept, path) catch return false;
    }
    for (folders.items) |path| {
        found.add(path, tag) catch |err| switch (err) {
            error.NotFound => continue,
            else => {
                is_all = false;
                continue;
            },
        };
        project.branch_folders.put(kept, path, {}) catch return false;
    }
    return is_all;
}

/// Watches those of `list` that exist. False without a watcher, or if it cannot
/// watch one of them.
fn watchAll(watcher: ?*watching.Watcher, list: []const []const u8, tag: u32) bool {
    const found = watcher orelse return false;
    var is_all = list.len > 0;
    for (list) |path| found.add(path, tag) catch |err| switch (err) {
        error.NotFound => {},
        else => is_all = false,
    };
    return is_all;
}

fn dataHash(arena: Allocator, io: Io, root: []const u8) u64 {
    var hash: std.hash.Wyhash = .init(0);
    for (data_files) |path| hashStat(&hash, io, std.fs.path.join(arena, &.{ root, path }) catch continue);
    return hash.final();
}

fn refsHash(arena: Allocator, io: Io, root: []const u8) u64 {
    const heads = git.run(arena, io, &.{ "-C", root, "for-each-ref", "refs/heads" }) catch return 0;
    return std.hash.Wyhash.hash(0, heads.stdout);
}

fn hashStat(hash: *std.hash.Wyhash, io: Io, path: []const u8) void {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return;
    hash.update(std.mem.asBytes(&stat.mtime.nanoseconds));
    hash.update(std.mem.asBytes(&stat.size));
}

fn noProject(arena: Allocator, url_name: []const u8) !Reply {
    return apiRefusal(arena, .not_found, "not_found", try std.fmt.allocPrint(arena, "there is no project {s}", .{url_name}));
}

fn configRefusal(arena: Allocator, err: anyerror) !Reply {
    return switch (err) {
        error.InvalidConfig => apiRefusal(arena, .internal_server_error, "invalid_config", "the global config is not valid: fix or delete it"),
        error.OutOfMemory => error.OutOfMemory,
        else => apiRefusal(arena, .internal_server_error, "internal_error", @errorName(err)),
    };
}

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
    // The Mermaid frame has an opaque origin, so the browser sends it no cookie. The
    // script holds no project data.
    const is_public = std.mem.eql(u8, path, "/mermaid.js");
    if (state.auth and !is_public and !hasToken(request.cookie, state)) {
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

/// The frame that draws a Mermaid diagram. Only it may run the code from the CDN; the page
/// sandboxes it without allow-same-origin, so that code cannot reach lh.
const mermaid_frame: Reply = .{
    .content_type = "text/html; charset=utf-8",
    .body = @embedFile("../resources/mermaid.html"),
    .headers = &.{.{
        .name = "content-security-policy",
        .value = "default-src 'none'; script-src 'self' https://cdn.jsdelivr.net; style-src 'unsafe-inline'; " ++
            "img-src data:; font-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'self'",
    }},
};

fn assetOf(path: []const u8) ?Reply {
    if (std.mem.eql(u8, path, "/app.js")) return .{ .content_type = "text/javascript; charset=utf-8", .body = @embedFile("app.js") };
    if (std.mem.eql(u8, path, "/app.css")) return .{ .content_type = "text/css; charset=utf-8", .body = @embedFile("app.css") };
    if (std.mem.eql(u8, path, "/mermaid.html")) return mermaid_frame;
    if (std.mem.eql(u8, path, "/mermaid.js")) return .{ .content_type = "text/javascript; charset=utf-8", .body = @embedFile("../resources/mermaid.js") };
    return null;
}

/// A page of an item in a project by its number: "/issues/3", "/proposals/3/files",
/// or "/3" and "/reviews/2" of an older lh.
const ItemPage = struct {
    under: Under,
    number: u32,
    /// "" or "/...", such as "/files".
    rest: []const u8,

    const Under = enum { issues, proposals, reviews, none };

    fn of(path: []const u8) ?ItemPage {
        inline for (.{ Under.issues, Under.proposals, Under.reviews, Under.none }) |under| {
            const prefix = if (under == .none) "/" else "/" ++ @tagName(under) ++ "/";
            if (std.mem.startsWith(u8, path, prefix)) {
                const tail = path[prefix.len..];
                const end = std.mem.findScalar(u8, tail, '/') orelse tail.len;
                if (end == 0 or std.mem.findNone(u8, tail[0..end], "0123456789") != null) return null;
                const number = std.fmt.parseInt(u32, tail[0..end], 10) catch return null;
                return .{ .under = under, .number = number, .rest = tail[end..] };
            }
        }
        return null;
    }

    /// The page of the item's kind, or null if it is this one or there is no such item.
    fn canonical(at: ItemPage, app: *App) !?[]const u8 {
        const id = if (at.under == .reviews)
            try db_mod.proposals.findByReview(&app.db, app.arena, at.number) orelse return null
        else
            at.number;
        const kind = try db_mod.items.findKind(&app.db, app.arena, id) orelse return null;
        const is_same = switch (kind) {
            .issue => at.under == .issues,
            .proposal => at.under == .proposals,
        };
        if (is_same) return null;
        return try std.fmt.allocPrint(app.arena, "/{t}s/{d}{s}", .{ kind, id, at.rest });
    }
};

// ---- Attached files ----

/// The most that a range without an end gets; a player asks for the rest later.
const max_open_range = 4 << 20;

/// "/files/<id>/<name>" of the project at `root`.
fn sendFile(app: *App, request: Request, path: []const u8, root: []const u8) !Reply {
    var parts = std.mem.splitScalar(u8, path["/files/".len..], '/');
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
    return .{
        .status = status,
        .content_type = try contentTypeOf(app.arena, attachment.media_type),
        .file = .{
            .attachment = attachment,
            .range = range,
            .db_path = try std.fs.path.join(app.arena, &.{ root, db_mod.db_path }),
        },
        .headers = headers.items,
    };
}

/// GET /api/projects/<name>/desk/raw?path=: a desk file as it is, such as an
/// image for its page.
fn sendDeskFile(app: *App, request: Request) !Reply {
    const arena = app.arena;
    if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "a desk file is only read here");
    const place = readDeskPlace(app, request) catch |err|
        return apiRefusal(arena, .bad_request, "invalid_request", app.db.explain(err) orelse return err);
    const bytes = desk_api.read(app, place) catch |err|
        return apiRefusal(arena, .not_found, "not_found", app.db.explain(err) orelse return err);
    return sendBytes(arena, place.path, bytes);
}

/// GET /api/projects/<name>/raw?at=: a file of a branch or commit as it is, such
/// as an image for the Files page.
fn sendRawFile(context: Context, request: Request) !Reply {
    const arena = context.app.arena;
    if (!request.isRead()) return apiRefusal(arena, .method_not_allowed, "invalid_request", "a file is only read here");
    const file = repository.readRaw(context, request.query()) catch |err|
        return apiRefusal(arena, .not_found, "not_found", context.app.db.explain(err) orelse return err);
    return sendBytes(arena, file.path, file.bytes);
}

/// The bytes of the file `name`, typed by its name; the sandbox keeps an SVG or
/// an HTML file from running code.
fn sendBytes(arena: Allocator, name: []const u8, bytes: []const u8) !Reply {
    return .{
        .content_type = try contentTypeOf(arena, media_types.ofName(name)),
        .body = bytes,
        .headers = &.{.{ .name = "content-security-policy", .value = "sandbox" }},
    };
}

/// Text is sent in UTF-8.
fn contentTypeOf(arena: Allocator, media_type: []const u8) ![]const u8 {
    if (!std.mem.startsWith(u8, media_type, "text/")) return media_type;
    return std.fmt.allocPrint(arena, "{s}; charset=utf-8", .{media_type});
}

fn readDeskPlace(app: *App, request: Request) !desk.Place {
    return desk_api.resolve(app, try request.query().get(&app.db, app.arena, "path") orelse "");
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
        .{ .{ .method = .GET, .target = "/mermaid.js", .host = host }, null },
        .{ .{ .method = .GET, .target = "/mermaid.html", .host = host }, .unauthorized },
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

test ProjectPath {
    const at = ProjectPath.of("/projects/my-app/issues/3", "/projects/") orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings("my-app", at.url_name);
    try testing.expectEqualStrings("/issues/3", at.rest);
    try testing.expectEqualStrings("", (ProjectPath.of("/projects/x", "/projects/") orelse return error.TestUnexpectedResult).rest);
    try testing.expectEqual(null, ProjectPath.of("/projects/", "/projects/"));
    try testing.expectEqual(null, ProjectPath.of("/issues", "/projects/"));
}

test ItemPage {
    const tab = ItemPage.of("/proposals/12/files") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(.proposals, tab.under);
    try testing.expectEqual(12, tab.number);
    try testing.expectEqualStrings("/files", tab.rest);
    try testing.expectEqual(.none, (ItemPage.of("/3") orelse return error.TestUnexpectedResult).under);
    try testing.expectEqual(.reviews, (ItemPage.of("/reviews/2") orelse return error.TestUnexpectedResult).under);
    try testing.expectEqual(null, ItemPage.of("/issues/new"));
    try testing.expectEqual(null, ItemPage.of("/issues"));
    try testing.expectEqual(null, ItemPage.of("/files/5/a.webp"));
    try testing.expectEqual(null, ItemPage.of("/+3"));
}

test parseRange {
    try testing.expectEqualDeep(Range{ .start = 0, .end = 2 }, parseRange("bytes=0-1", 10));
    try testing.expectEqualDeep(Range{ .start = 5, .end = 10 }, parseRange("bytes=5-", 10));
    try testing.expectEqualDeep(Range{ .start = 7, .end = 10 }, parseRange("bytes=-3", 10));
    try testing.expectEqualDeep(Range{ .start = 8, .end = 10 }, parseRange("bytes=8-99", 10));
    try testing.expectEqual(null, parseRange("bytes=10-", 10));
    try testing.expectEqual(null, parseRange("bytes=0-1,3-4", 10));
}

test contentTypeOf {
    const reply = try sendBytes(testing.allocator, "logo.svg", "<svg/>");
    try testing.expectEqualStrings("image/svg+xml", reply.content_type);
    try testing.expectEqualStrings("sandbox", reply.headers[0].value);
    const text = try contentTypeOf(testing.allocator, "text/markdown");
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("text/markdown; charset=utf-8", text);
}
