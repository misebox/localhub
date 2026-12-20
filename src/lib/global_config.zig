//! The one config of lh for all projects, $XDG_CONFIG_HOME/localhub/config.json,
//! and the folder where `lh serve` keeps its state. docs/design.md, "複数のプロジェクト".
//!
//!     {
//!       "port": 10641,
//!       "strict_port": false,
//!       "time_zone": "Asia/Tokyo",
//!       "max_runs": 4,
//!       "projects": [
//!         {"name":"sqbyte","path":"/Users/me/work/sqbyte","visible":true}
//!       ]
//!     }
//!
//! Keys lh does not know are ignored, and dropped when it writes the file.

const std = @import("std");
const Io = std.Io;
const files = @import("files.zig");

const Allocator = std.mem.Allocator;

pub const default_port: u16 = 10641;
/// The most `max_runs` can be.
pub const max_max_runs: u16 = 256;

/// Half the CPU cores, at least 1.
pub fn defaultMaxRuns() u16 {
    const cores = std.Thread.getCpuCount() catch 2;
    return @intCast(@max(1, @min(cores / 2, max_max_runs)));
}
pub const max_name_length = 64;

pub const Project = struct {
    /// The management name, which pages and commands find the project by.
    name: []const u8,
    /// The root of the project: absolute, with symbolic links resolved.
    path: []const u8,
    /// Whether the dashboard shows it.
    visible: bool = true,

    /// On one line, inside the indented file.
    pub fn jsonStringify(project: Project, jws: anytype) !void {
        try jws.beginWriteRaw();
        const fields = .{ .name = project.name, .path = project.path, .visible = project.visible };
        try std.json.Stringify.value(fields, .{}, jws.writer);
        jws.endWriteRaw();
    }
};

pub const Config = struct {
    port: u16 = default_port,
    strict_port: bool = false,
    /// The IANA time zone the pages show times in, such as Asia/Tokyo; empty is the browser's.
    time_zone: []const u8 = "",
    /// How many commands run at once across all projects; 0 is `defaultMaxRuns`.
    max_runs: u16 = 0,
    projects: []const Project = &.{},

    pub fn runLimit(config: Config) u16 {
        return if (config.max_runs > 0) config.max_runs else defaultMaxRuns();
    }

    /// The project whose URL form is `url_name`, ignoring case.
    pub fn findByUrlName(config: Config, url_name: []const u8) ?usize {
        var buffer: [max_name_length]u8 = undefined;
        for (config.projects, 0..) |project, i| {
            if (std.ascii.eqlIgnoreCase(urlNameInto(&buffer, project.name), url_name)) return i;
        }
        return null;
    }

    pub fn findByPath(config: Config, path: []const u8) ?usize {
        for (config.projects, 0..) |project, i| {
            if (std.mem.eql(u8, project.path, path)) return i;
        }
        return null;
    }
};

// ---- Names ----

/// Why `name` cannot be a management name, or null if it can.
pub fn checkName(name: []const u8) ?[]const u8 {
    if (name.len == 0) return "the name is empty";
    if (name.len > max_name_length) return "the name is longer than 64 characters";
    for (name) |c| {
        if (c == ' ' or std.ascii.isControl(c)) return "the name has a space or a control character";
    }
    return null;
}

/// The form of a name in URLs: "my.app" is "my-app". Fits as names are 64 bytes at most.
pub fn urlNameInto(buffer: *[max_name_length]u8, name: []const u8) []const u8 {
    const length = @min(name.len, max_name_length);
    for (name[0..length], buffer[0..length]) |c, *out| {
        out.* = if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') c else '-';
    }
    return buffer[0..length];
}

pub fn urlName(arena: Allocator, name: []const u8) ![]const u8 {
    var buffer: [max_name_length]u8 = undefined;
    return arena.dupe(u8, urlNameInto(&buffer, name));
}

/// `name` with spaces and control characters made "-", cut to 64 bytes: the
/// default name of a project, from its repository name.
pub fn defaultName(arena: Allocator, name: []const u8) ![]const u8 {
    const copy = try arena.dupe(u8, name[0..@min(name.len, max_name_length)]);
    for (copy) |*c| if (c.* == ' ' or std.ascii.isControl(c.*)) {
        c.* = '-';
    };
    return copy;
}

// ---- Registration ----

/// Registers the project at `root` as `name`, or renames it. A change for `update`.
pub const Registration = struct {
    root: []const u8,
    name: []const u8,
    /// Set to the name that clashes on error.NameTaken.
    clash: *[]const u8,

    /// error.NameTaken if another project has the same URL form, ignoring case.
    pub fn check(registration: Registration, config: Config) !void {
        var buffer: [max_name_length]u8 = undefined;
        const url_name = urlNameInto(&buffer, registration.name);
        const own = config.findByPath(registration.root);
        if (config.findByUrlName(url_name)) |i| if (i != own) {
            registration.clash.* = config.projects[i].name;
            return error.NameTaken;
        };
    }

    /// Whether the config has it already, by that name.
    pub fn isDone(registration: Registration, config: Config) bool {
        const i = config.findByPath(registration.root) orelse return false;
        return std.mem.eql(u8, config.projects[i].name, registration.name);
    }

    pub fn apply(registration: Registration, arena: Allocator, config: *Config) !void {
        try registration.check(config.*);
        if (config.findByPath(registration.root)) |i| {
            const projects = try arena.dupe(Project, config.projects);
            projects[i].name = registration.name;
            config.projects = projects;
        } else {
            const project: Project = .{ .name = registration.name, .path = registration.root };
            config.projects = try std.mem.concat(arena, Project, &.{ config.projects, &.{project} });
        }
    }
};

/// Whether the folder of a registered project is gone.
pub fn isMissing(io: Io, root: []const u8) bool {
    Io.Dir.cwd().access(io, root, .{}) catch |err| return err == error.FileNotFound;
    return false;
}

/// Takes the project at `root` out. A change for `update`.
pub const Removal = struct {
    root: []const u8,

    pub fn apply(removal: Removal, arena: Allocator, config: *Config) !void {
        const i = config.findByPath(removal.root) orelse return;
        config.projects = try std.mem.concat(arena, Project, &.{ config.projects[0..i], config.projects[i + 1 ..] });
    }
};

// ---- Places ----

/// Where the config and the state of `lh serve` are.
pub const Dirs = struct {
    /// "$XDG_CONFIG_HOME/localhub"
    config: []const u8,
    /// "$XDG_STATE_HOME/localhub"
    state: []const u8,

    pub fn fromEnviron(arena: Allocator, environ: *const std.process.Environ.Map) !Dirs {
        return .{
            .config = try baseDir(arena, environ, "XDG_CONFIG_HOME", ".config"),
            .state = try baseDir(arena, environ, "XDG_STATE_HOME", ".local/state"),
        };
    }

    pub fn configPath(dirs: Dirs, arena: Allocator) ![]const u8 {
        return std.fs.path.join(arena, &.{ dirs.config, "config.json" });
    }

    fn lockPath(dirs: Dirs, arena: Allocator) ![]const u8 {
        return std.fs.path.join(arena, &.{ dirs.config, "config.lock" });
    }
};

/// The current directory as it is registered: absolute, with symbolic links resolved.
pub fn currentRoot(arena: Allocator, io: Io) ![]const u8 {
    return Io.Dir.cwd().realPathFileAlloc(io, ".", arena);
}

/// "$<variable>/localhub", else "$HOME/<fallback>/localhub". A relative value is ignored, as XDG says.
fn baseDir(arena: Allocator, environ: *const std.process.Environ.Map, variable: []const u8, fallback: []const u8) ![]const u8 {
    if (environ.get(variable)) |dir| {
        if (std.fs.path.isAbsolute(dir)) return std.fs.path.join(arena, &.{ dir, "localhub" });
    }
    const home = environ.get("HOME") orelse return error.NoHome;
    return std.fs.path.join(arena, &.{ home, fallback, "localhub" });
}

// ---- Reading and writing ----

/// The config, or the defaults if there is no file. error.InvalidConfig if it is not the JSON lh writes.
pub fn read(arena: Allocator, io: Io, dirs: Dirs) !Config {
    const text = try files.readOptional(io, arena, try dirs.configPath(arena), 1 << 20) orelse return .{};
    return parse(arena, text);
}

/// Locks the config, reads it, lets `change.apply(arena, *Config)` change it and
/// writes it. error.ConfigLocked if another process holds the lock.
pub fn update(arena: Allocator, io: Io, dirs: Dirs, change: anytype) !void {
    try Io.Dir.cwd().createDirPath(io, dirs.config);
    const lock = Io.Dir.cwd().createFile(io, try dirs.lockPath(arena), .{
        .truncate = false,
        .lock = .exclusive,
        .lock_nonblocking = true,
    }) catch |err| switch (err) {
        error.WouldBlock => return error.ConfigLocked,
        else => return err,
    };
    defer {
        lock.unlock(io);
        lock.close(io);
    }
    var config = try read(arena, io, dirs);
    try change.apply(arena, &config);
    try files.writeAtomic(io, try dirs.configPath(arena), try format(arena, config));
}

pub fn parse(arena: Allocator, text: []const u8) !Config {
    const config = std.json.parseFromSliceLeaky(Config, arena, text, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidConfig,
    };
    if (config.port == 0 or !isTimeZoneName(config.time_zone) or config.max_runs > max_max_runs) return error.InvalidConfig;
    return config;
}

/// Whether `name` can be an IANA time zone name, such as Asia/Tokyo or Etc/GMT+9, or is empty.
/// The browser checks that the zone exists.
pub fn isTimeZoneName(name: []const u8) bool {
    if (name.len > max_name_length or std.mem.startsWith(u8, name, "/")) return false;
    if (std.mem.indexOf(u8, name, "..") != null) return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_+-/", c) == null) return false;
    }
    return true;
}

pub fn format(arena: Allocator, config: Config) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    try std.json.Stringify.value(config, .{ .whitespace = .indent_2 }, &out.writer);
    try out.writer.writeByte('\n');
    return out.written();
}

const testing = std.testing;

test "parse and format" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const config = try parse(arena,
        \\{"port": 4000, "strict_port": true, "time_zone": "Asia/Tokyo", "max_runs": 3, "theme": "dark",
        \\ "projects": [{"name": "sqbyte", "path": "/Users/me/work/my \"app\"", "color": "red"},
        \\              {"name": "b", "path": "/b", "visible": false}]}
    );
    try testing.expectEqual(4000, config.port);
    try testing.expect(config.strict_port);
    try testing.expectEqual(3, config.runLimit());
    try testing.expectEqual(2, config.projects.len);
    try testing.expectEqualStrings("/Users/me/work/my \"app\"", config.projects[0].path);
    try testing.expect(config.projects[0].visible);
    try testing.expect(!config.projects[1].visible);

    const written = try format(arena, config);
    try testing.expectEqualStrings(
        \\{
        \\  "port": 4000,
        \\  "strict_port": true,
        \\  "time_zone": "Asia/Tokyo",
        \\  "max_runs": 3,
        \\  "projects": [
        \\    {"name":"sqbyte","path":"/Users/me/work/my \"app\"","visible":true},
        \\    {"name":"b","path":"/b","visible":false}
        \\  ]
        \\}
        \\
    , written);
    try testing.expectEqualStrings(written, try format(arena, try parse(arena, written)));

    const empty = try parse(arena, "{}");
    try testing.expectEqual(default_port, empty.port);
    try testing.expectEqualStrings("{\n  \"port\": 10641,\n  \"strict_port\": false,\n  \"time_zone\": \"\",\n  \"max_runs\": 0,\n  \"projects\": []\n}\n", try format(arena, empty));
    try testing.expectEqual(defaultMaxRuns(), empty.runLimit());
    try testing.expect(defaultMaxRuns() >= 1);

    for ([_][]const u8{
        "",
        "{\"port\": 70000}",
        "{\"port\": 0}",
        "{\"strict_port\": \"yes\"}",
        "{\"time_zone\": \"../etc/passwd\"}",
        "{\"time_zone\": \"Asia Tokyo\"}",
        "{\"max_runs\": 257}",
        "{\"max_runs\": -1}",
        "{\"projects\": [{\"name\": \"x\"}]}",
        "{\"projects\": {}}",
        "[]",
    }) |text| {
        try testing.expectError(error.InvalidConfig, parse(arena, text));
    }
}

test "names" {
    try testing.expectEqual(null, checkName("my.app"));
    try testing.expect(checkName("") != null);
    try testing.expect(checkName("a b") != null);
    try testing.expect(checkName("a\tb") != null);
    const long: [max_name_length + 1]u8 = @splat('x');
    try testing.expect(checkName(&long) != null);
    var buffer: [max_name_length]u8 = undefined;
    try testing.expectEqualStrings("my-app-_x-", urlNameInto(&buffer, "my.app/_x日"[0..10]));

    const config: Config = .{ .projects = &.{
        .{ .name = "My.App", .path = "/a" },
        .{ .name = "b", .path = "/b" },
    } };
    try testing.expectEqual(0, config.findByUrlName("my-app"));
    try testing.expectEqual(null, config.findByUrlName("my.app"));
    try testing.expectEqual(1, config.findByPath("/b"));
}

test Registration {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var config: Config = .{ .projects = &.{.{ .name = "My.App", .path = "/a" }} };
    var clash: []const u8 = "";

    try testing.expectEqualStrings("a-b-c", try defaultName(arena, "a b\tc"));
    const taken: Registration = .{ .root = "/b", .name = "my_app", .clash = &clash };
    try taken.apply(arena, &config);
    try testing.expectError(error.NameTaken, (Registration{ .root = "/c", .name = "MY-APP", .clash = &clash }).apply(arena, &config));
    try testing.expectEqualStrings("My.App", clash);
    try testing.expect(taken.isDone(config));

    // The project itself may keep its URL form, with other letters.
    try (Registration{ .root = "/a", .name = "my-app", .clash = &clash }).apply(arena, &config);
    try testing.expectEqualStrings("my-app", config.projects[0].name);
    try testing.expectEqual(2, config.projects.len);

    try (Removal{ .root = "/a" }).apply(arena, &config);
    try testing.expectEqual(1, config.projects.len);
    try testing.expectEqualStrings("/b", config.projects[0].path);
}

test "Dirs.fromEnviron" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("HOME", "/home/me");
    try environ.put("XDG_STATE_HOME", "relative");
    var dirs: Dirs = try .fromEnviron(arena, &environ);
    try testing.expectEqualStrings("/home/me/.config/localhub", dirs.config);
    try testing.expectEqualStrings("/home/me/.local/state/localhub", dirs.state);
    try environ.put("XDG_CONFIG_HOME", "/xdg");
    dirs = try .fromEnviron(arena, &environ);
    try testing.expectEqualStrings("/xdg/localhub/config.json", try dirs.configPath(arena));
}

test update {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fs.path.join(arena, &.{ ".zig-cache", "tmp", &tmp.sub_path, "localhub" });
    const dirs: Dirs = .{ .config = dir, .state = dir };

    const AddProject = struct {
        name: []const u8,
        fn apply(change: @This(), change_arena: Allocator, config: *Config) !void {
            config.projects = try std.mem.concat(change_arena, Project, &.{ config.projects, &.{.{ .name = change.name, .path = "/p" }} });
        }
    };
    try update(arena, testing.io, dirs, AddProject{ .name = "a" });
    try update(arena, testing.io, dirs, AddProject{ .name = "b" });
    const config = try read(arena, testing.io, dirs);
    try testing.expectEqual(2, config.projects.len);
    try testing.expectEqualStrings("b", config.projects[1].name);
    try testing.expect(!isMissing(testing.io, dir));
    try testing.expect(isMissing(testing.io, try std.fs.path.join(arena, &.{ dir, "gone" })));

    const held = try Io.Dir.cwd().openFile(testing.io, try dirs.lockPath(arena), .{ .lock = .exclusive });
    defer held.close(testing.io);
    try testing.expectError(error.ConfigLocked, update(arena, testing.io, dirs, AddProject{ .name = "c" }));
}
