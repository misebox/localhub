//! Finds the running `lh serve` and opens its pages in the browser.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const App = @import("app.zig").App;
const cli = @import("cli.zig");
const files = @import("files.zig");
const global_config = @import("global_config.zig");
const refs = @import("refs.zig");

const Allocator = std.mem.Allocator;
const Dirs = global_config.Dirs;

/// "<port> <token> <auth|open>" of the last `lh serve`, in the state folder. The
/// token is kept, so the browser's cookie stays good after a restart on the same port.
fn statePath(arena: Allocator, dirs: Dirs) ![]const u8 {
    return std.fs.path.join(arena, &.{ dirs.state, "serve" });
}

pub const Options = struct {
    web: bool = false,
    no_open: bool = false,

    /// Whether `arg` is one of the options; it is set then.
    pub fn take(options: *Options, arg: []const u8) bool {
        if (std.mem.eql(u8, arg, "--web")) {
            options.web = true;
        } else if (std.mem.eql(u8, arg, "--no-open")) {
            options.no_open = true;
        } else return false;
        return true;
    }

    /// To call after the last argument.
    pub fn check(options: Options, io: Io) void {
        if (options.no_open and !options.web) cli.fail(io, "--no-open applies to --web", .{});
    }
};

pub const State = struct {
    port: u16,
    token: []const u8,
    /// False with `lh serve --no-auth`: no token is asked for.
    auth: bool,

    /// Browsers share cookies between the ports of a host, so the name has the port.
    pub fn cookieName(state: State, buffer: *[16]u8) []const u8 {
        return std.fmt.bufPrint(buffer, "lh_{d}", .{state.port}) catch unreachable; // "lh_65535" fits
    }

    /// The URL that opens `path`, such as "/3": through /auth/<token>, which sets
    /// the cookie, unless the server asks for no token.
    pub fn url(state: State, arena: Allocator, path: []const u8) ![]const u8 {
        if (!state.auth) return std.fmt.allocPrint(arena, "http://127.0.0.1:{d}{s}", .{ state.port, path });
        if (std.mem.eql(u8, path, "/")) return std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/auth/{s}", .{ state.port, state.token });
        var out: Io.Writer.Allocating = .init(arena);
        try out.writer.print("http://127.0.0.1:{d}/auth/{s}?next=", .{ state.port, state.token });
        try refs.writeEncoded(&out.writer, path);
        return out.written();
    }
};

pub fn readState(arena: Allocator, io: Io, dirs: Dirs) !?State {
    const text = try files.readOptional(io, arena, try statePath(arena, dirs), 256) orelse return null;
    var fields = std.mem.tokenizeAny(u8, text, " \n");
    const port = std.fmt.parseInt(u16, fields.next() orelse return null, 10) catch return null;
    const token = fields.next() orelse return null;
    return .{ .port = port, .token = token, .auth = !std.mem.eql(u8, fields.next() orelse "auth", "open") };
}

pub fn writeState(arena: Allocator, io: Io, dirs: Dirs, state: State) !void {
    try Io.Dir.cwd().createDirPath(io, dirs.state);
    const mode = if (state.auth) "auth" else "open";
    try files.writeAtomic(io, try statePath(arena, dirs), try std.fmt.allocPrint(arena, "{d} {s} {s}\n", .{ state.port, state.token, mode }));
}

/// Opens a page of this project in the running `lh serve`, or only prints its
/// URL. `path` is from the project's pages: "/3".
pub fn open(app: *App, path: []const u8, options: Options) !void {
    const arena = app.arena;
    const io = app.io;
    const environ = app.environ orelse return error.NoEnviron;
    const dirs = try Dirs.fromEnviron(arena, environ);
    const not_running = "lh serve is not running; start it in another terminal with `lh serve`";
    const state = try readState(arena, io, dirs) orelse cli.fail(io, not_running, .{});
    if (!isServing(io, state)) cli.fail(io, not_running, .{});

    const config = global_config.read(arena, io, dirs) catch |err| switch (err) {
        error.InvalidConfig => cli.fail(io, "{s} is not valid", .{try dirs.configPath(arena)}),
        else => return err,
    };
    const root = try global_config.currentRoot(arena, io);
    const index = config.findByPath(root) orelse cli.fail(io, "this project is not registered: run `lh update`", .{});
    const project_path = try std.fmt.allocPrint(arena, "/projects/{s}{s}", .{
        try global_config.urlName(arena, config.projects[index].name),
        if (std.mem.eql(u8, path, "/")) "" else path,
    });
    const url = try state.url(arena, project_path);
    try cli.print(io, "{s}\n", .{url});
    if (!options.no_open and !openInBrowser(arena, io, url)) {
        cli.warn(io, "could not open a browser; open the URL above", .{});
    }
}

/// Whether the `lh serve` of this project answers: only it accepts its token.
pub fn isServing(io: Io, state: State) bool {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(state.port) };
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    defer stream.close(io);
    var write_buffer: [512]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    var name_buffer: [16]u8 = undefined;
    writer.interface.print(
        "GET /api/revision HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nCookie: {s}={s}\r\nConnection: close\r\n\r\n",
        .{ state.port, state.cookieName(&name_buffer), state.token },
    ) catch return false;
    writer.interface.flush() catch return false;
    var read_buffer: [256]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    const line = reader.interface.takeDelimiterExclusive('\n') catch return false;
    return std.mem.startsWith(u8, line, "HTTP/1.1 200");
}

/// False if there is no browser to open.
pub fn openInBrowser(arena: Allocator, io: Io, url: []const u8) bool {
    const opener = if (builtin.os.tag == .macos) "open" else "xdg-open";
    const result = std.process.run(arena, io, .{ .argv = &.{ opener, url } }) catch return false;
    return result.term == .exited and result.term.exited == 0;
}

test "State.url" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const state: State = .{ .port = 4000, .token = "abc", .auth = true };
    try std.testing.expectEqualStrings("http://127.0.0.1:4000/auth/abc", try state.url(arena.allocator(), "/"));
    try std.testing.expectEqualStrings("http://127.0.0.1:4000/auth/abc?next=/3", try state.url(arena.allocator(), "/3"));
}
