//! Answers the requests about all projects: `/api/projects`, the registration of a
//! project and `/api/global-settings`. docs/design.md, "複数のプロジェクト".

const std = @import("std");
const Io = std.Io;
const global_config = @import("../lib/global_config.zig");
const json = @import("../lib/json.zig");
const router = @import("router.zig");

const Allocator = std.mem.Allocator;
const Answer = router.Answer;
const Config = global_config.Config;
const Dirs = global_config.Dirs;
const Summary = @import("../lib/db.zig").items.Summary;

/// What the dashboard shows of a project.
pub const Project = struct {
    name: []const u8,
    url_name: []const u8,
    path: []const u8,
    /// Null when it cannot be opened.
    repository_name: ?[]const u8,
    is_visible: bool,
    open_issues: u32 = 0,
    open_proposals: u32 = 0,
    last_activity_at: ?[]const u8 = null,
    /// Why it cannot be opened.
    problem: ?[]const u8 = null,
    /// Its folder is gone.
    is_missing: bool = false,
    /// The version of lh that wrote its files; empty if none did, null if they cannot be read.
    version: ?[]const u8 = null,

    pub fn of(arena: Allocator, registered: global_config.Project) !Project {
        return .{
            .name = registered.name,
            .url_name = try global_config.urlName(arena, registered.name),
            .path = registered.path,
            .repository_name = null,
            .is_visible = registered.visible,
        };
    }

    pub fn withSummary(project: Project, repository_name: []const u8, summary: Summary) Project {
        var copy = project;
        copy.repository_name = repository_name;
        copy.open_issues = summary.open_issues;
        copy.open_proposals = summary.open_proposals;
        copy.last_activity_at = summary.last_activity_at;
        return copy;
    }
};

/// The projects, the last active first; those that cannot be opened last.
pub fn listProjects(arena: Allocator, projects: []Project) ![]const u8 {
    std.mem.sort(Project, projects, {}, isMoreActive);
    return json.text(arena, .{ .projects = projects });
}

fn isMoreActive(_: void, a: Project, b: Project) bool {
    const a_at = a.last_activity_at orelse "";
    const b_at = b.last_activity_at orelse "";
    if (!std.mem.eql(u8, a_at, b_at)) return std.mem.order(u8, a_at, b_at) == .gt;
    return std.mem.order(u8, a.name, b.name) == .lt;
}

/// PATCH /api/projects/<name>/registration {name?, isVisible?}
pub fn changeRegistration(arena: Allocator, io: Io, dirs: Dirs, url_name: []const u8, body: []const u8) !Answer {
    const Body = struct { name: ?[]const u8 = null, isVisible: ?bool = null };
    const change = parse(arena, Body, body) catch |err| return refuse(arena, err, "invalid body");
    if (change.name) |name| if (global_config.checkName(name)) |reason| return router.refusal(arena, .bad_request, "invalid_request", reason);

    const Change = struct {
        url_name: []const u8,
        body: Body,
        clash: *[]const u8,
        changed: *global_config.Project,

        pub fn apply(c: @This(), change_arena: Allocator, config: *Config) !void {
            const i = config.findByUrlName(c.url_name) orelse return error.NotFound;
            const projects = try change_arena.dupe(global_config.Project, config.projects);
            if (c.body.name) |name| {
                const registration: global_config.Registration = .{ .root = projects[i].path, .name = name, .clash = c.clash };
                try registration.check(config.*);
                projects[i].name = name;
            }
            if (c.body.isVisible) |is_visible| projects[i].visible = is_visible;
            config.projects = projects;
            c.changed.* = projects[i];
        }
    };
    var clash: []const u8 = "";
    var changed: global_config.Project = undefined;
    global_config.update(arena, io, dirs, Change{ .url_name = url_name, .body = change, .clash = &clash, .changed = &changed }) catch |err| {
        const message = switch (err) {
            error.NotFound => try std.fmt.allocPrint(arena, "there is no project {s}", .{url_name}),
            error.NameTaken => try std.fmt.allocPrint(arena, "the project {s} has the same name in URLs", .{clash}),
            else => "",
        };
        return refuse(arena, err, message);
    };
    return .{ .status = .ok, .body = try json.text(arena, .{
        .name = changed.name,
        .url_name = try global_config.urlName(arena, changed.name),
        .is_visible = changed.visible,
    }) };
}

/// DELETE /api/projects/<name>/registration: takes a project whose folder is gone
/// out of the global config. Returns why it did not, or null.
pub fn removeRegistration(arena: Allocator, io: Io, dirs: Dirs, url_name: []const u8) !?Answer {
    const Change = struct {
        io: Io,
        url_name: []const u8,

        pub fn apply(c: @This(), change_arena: Allocator, config: *Config) !void {
            const i = config.findByUrlName(c.url_name) orelse return error.NotFound;
            const root = config.projects[i].path;
            if (!global_config.isMissing(c.io, root)) return error.FolderExists;
            try (global_config.Removal{ .root = root }).apply(change_arena, config);
        }
    };
    global_config.update(arena, io, dirs, Change{ .io = io, .url_name = url_name }) catch |err| {
        if (err == error.FolderExists) {
            return try router.refusal(arena, .conflict, "invalid_state", "its folder exists: run `lh uninstall` in it");
        }
        return try refuse(arena, err, try std.fmt.allocPrint(arena, "there is no project {s}", .{url_name}));
    };
    return null;
}

/// GET /api/global-settings
pub fn viewSettings(arena: Allocator, config: Config, dirs: Dirs) !Answer {
    return .{ .status = .ok, .body = try json.text(arena, .{
        .port = config.port,
        .strict_port = config.strict_port,
        .time_zone = config.time_zone,
        .max_runs = config.max_runs,
        .default_max_runs = global_config.defaultMaxRuns(),
        .path = try dirs.configPath(arena),
    }) };
}

/// PATCH /api/global-settings {port?, strictPort?, timeZone?, maxRuns?}
pub fn changeSettings(arena: Allocator, io: Io, dirs: Dirs, body: []const u8) !Answer {
    const Body = struct { port: ?u16 = null, strictPort: ?bool = null, timeZone: ?[]const u8 = null, maxRuns: ?u16 = null };
    const change = parse(arena, Body, body) catch |err| return refuse(arena, err, "invalid body");
    if (change.port == 0) return router.refusal(arena, .bad_request, "invalid_request", "the port must be 1 to 65535");
    if (change.maxRuns) |max_runs| if (max_runs > global_config.max_max_runs) {
        return router.refusal(arena, .bad_request, "invalid_request", "max_runs must be 0 to 256; 0 is half the CPU cores");
    };
    if (change.timeZone) |zone| {
        if (!global_config.isTimeZoneName(zone)) {
            return router.refusal(arena, .bad_request, "invalid_request", "the time zone must be an IANA name such as Asia/Tokyo, or empty");
        }
    }
    const Change = struct {
        body: Body,
        pub fn apply(c: @This(), _: Allocator, config: *Config) !void {
            if (c.body.port) |port| config.port = port;
            if (c.body.strictPort) |strict| config.strict_port = strict;
            if (c.body.timeZone) |zone| config.time_zone = zone;
            if (c.body.maxRuns) |max_runs| config.max_runs = max_runs;
        }
    };
    global_config.update(arena, io, dirs, Change{ .body = change }) catch |err| return refuse(arena, err, "");
    return viewSettings(arena, try global_config.read(arena, io, dirs), dirs);
}

/// The body of POST /api/update {project?}: the name in URLs of the one project
/// to update, or null for all. An empty body is all.
pub fn updatedProject(arena: Allocator, body: []const u8) !?[]const u8 {
    if (std.mem.trim(u8, body, " \t\r\n").len == 0) return null;
    const Body = struct { project: ?[]const u8 = null };
    return (try parse(arena, Body, body)).project;
}

fn parse(arena: Allocator, comptime T: type, body: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, arena, body, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidRequest,
    };
}

fn refuse(arena: Allocator, err: anyerror, message: []const u8) !Answer {
    return switch (err) {
        error.InvalidRequest => router.refusal(arena, .bad_request, "invalid_request", message),
        error.NotFound => router.refusal(arena, .not_found, "not_found", message),
        error.NameTaken => router.refusal(arena, .conflict, "name_taken", message),
        error.ConfigLocked => router.refusal(arena, .conflict, "config_locked", "another lh is changing the global config: try again"),
        error.InvalidConfig => router.refusal(arena, .internal_server_error, "invalid_config", "the global config is not valid: fix or delete it"),
        error.OutOfMemory => error.OutOfMemory,
        else => router.refusal(arena, .internal_server_error, "internal_error", @errorName(err)),
    };
}
