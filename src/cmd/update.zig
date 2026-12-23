const std = @import("std");
const Io = std.Io;
const claude = @import("../lib/claude.zig");
const cli = @import("../lib/cli.zig");
const files = @import("../lib/files.zig");
const global_config = @import("../lib/global_config.zig");
const paths = @import("../lib/paths.zig");
const config_mod = @import("../lib/config.zig");
const db_path = @import("../lib/db.zig").db_path;
const legacy = @import("legacy.zig");
const lock_mod = @import("../lib/lock.zig");
const migrate = @import("../lib/migrate.zig");
const templates = @import("../lib/templates.zig");
const version = @import("build_options").version;

const Allocator = std.mem.Allocator;

/// Directories under .localhub/ that every command expects.
pub const data_dirs = [_][]const u8{
    paths.localhub_dir ++ "/memory",
    paths.localhub_dir ++ "/tmp",
    paths.cache_dir,
};

/// .localhub/ keeps itself out of git, with all that is in it.
pub const gitignore_path = paths.localhub_dir ++ "/.gitignore";
pub const gitignore = "*\n";

const Action = enum { create, update };

pub fn run(allocator: std.mem.Allocator, io: Io, environ: *const std.process.Environ.Map, args: []const [:0]const u8) !void {
    const usage = "usage: lh update [--name <name>] [--dry-run]";
    var dry_run = false;
    var name: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--dry-run")) {
            dry_run = true;
        } else if (std.mem.eql(u8, args[i], "--name")) {
            i += 1;
            if (i == args.len) cli.fail(io, "--name needs a name ({s})", .{usage});
            name = args[i];
        } else {
            cli.fail(io, "unknown argument: {s} ({s})", .{ args[i], usage });
        }
    }
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const repository = try config_mod.read(arena, io, config_mod.path);
    const registering: Registering = try .prepare(arena, io, environ, name, repository.repository_name);

    if (dry_run) try cli.write(io, "Dry run: nothing is written.\n");
    try moveToDatabase(allocator, io, environ.get("HOME"), dry_run);
    try apply(allocator, io, dry_run);
    try legacy.cleanUp(allocator, arena, io, .{ .dry_run = dry_run });
    try registering.finish(arena, io, dry_run);
    try hintClaude(arena, io, environ);
}

fn moveToDatabase(allocator: std.mem.Allocator, io: Io, home: ?[]const u8, dry_run: bool) !void {
    if (!migrate.isNeeded(io)) return;
    const counts = migrate.run(allocator, io, home, dry_run) catch |err| switch (err) {
        error.OtherData => cli.fail(io, "{s} has other data than the files in {s}/issues and {s}/reviews; nothing was changed", .{
            db_path, paths.localhub_dir, paths.localhub_dir,
        }),
        else => cli.fail(io, "could not move the issues and reviews to {s}: {t}; they are still in files", .{ db_path, err }),
    };
    var note_buf: [160]u8 = undefined;
    const note = try std.fmt.bufPrint(&note_buf, "{d} issues, {d} reviews as {d} proposals; old files moved to {s}/backup/", .{
        counts.issues, counts.reviews, counts.proposals, paths.localhub_dir,
    });
    try report(io, .create, db_path, note);
}

/// Print one line per change in .localhub/ and, unless dry_run, make it.
pub fn apply(allocator: std.mem.Allocator, io: Io, dry_run: bool) !void {
    var missing_dirs: usize = 0;
    for (data_dirs) |dir| {
        if (files.exists(io, dir)) continue;
        missing_dirs += 1;
        if (!dry_run) try Io.Dir.cwd().createDirPath(io, dir);
    }
    if (missing_dirs > 0) try report(io, .create, paths.localhub_dir ++ "/", "data directories");

    const current = try files.readOptional(io, allocator, gitignore_path, 1 << 10);
    defer if (current) |c| allocator.free(c);
    if (!std.mem.eql(u8, current orelse "", gitignore)) {
        try report(io, if (current == null) .create else .update, gitignore_path, "keeps .localhub/ out of git");
        if (!dry_run) try files.writeAtomic(io, gitignore_path, gitignore);
    }

    for (std.enums.values(templates.Kind)) |kind| {
        const file = templates.fileOf(kind);
        if (files.exists(io, file.path)) continue;
        try report(io, .create, file.path, "the default template, yours to change");
        if (dry_run) continue;
        try Io.Dir.cwd().createDirPath(io, templates.dir);
        try files.writeAtomic(io, file.path, file.missing);
    }

    try updateConfig(allocator, io, dry_run);
}

/// Tells how to set up Claude Code when lh's hooks are in neither this project
/// nor the user's settings, and how to update hooks with the older command names.
pub fn hintClaude(arena: Allocator, io: Io, environ: *const std.process.Environ.Map) !void {
    const user = claude.Place.user(arena, environ) catch null;
    for ([_]?claude.Place{ claude.Place.project, user }) |found| {
        const place = found orelse continue;
        if (place.hooks(arena, io) != .older) continue;
        try cli.print(io, "\nlh's hooks in {s} use the older command names, which still work. Update them\nand the skills with `lh claude install{s}`.\n", .{
            place.settings, if (place.global) " --global" else "",
        });
    }
    if (claude.isInstalledAnywhere(arena, io, environ)) return;
    try cli.write(io,
        \\
        \\Claude Code does not have lh's skills and hooks yet. Add them with
        \\  lh claude install            in this project (.claude/)
        \\  lh claude install --global   in all projects (~/.claude/)
        \\
    );
}

/// Record in .localhub/config the lh version that wrote the files, and replace
/// a repository name that is not valid UTF-8 with the directory name. Before
/// `lh init` has written the config (init --dry-run), there is nothing to do.
fn updateConfig(allocator: std.mem.Allocator, io: Io, dry_run: bool) !void {
    if (!files.exists(io, config_mod.path)) return;
    var cfg = try config_mod.read(allocator, io, config_mod.path);
    defer cfg.deinit(allocator);

    const root = try std.process.currentPathAlloc(io, allocator);
    defer allocator.free(root);
    const directory_name = std.fs.path.basename(root);

    const is_old = !std.mem.eql(u8, cfg.version, version);
    const is_name_broken = needsName(cfg.repository_name, directory_name);
    if (!is_old and !is_name_broken) return;

    if (is_old) {
        const old = if (cfg.version.len > 0) cfg.version else "none";
        const note = try std.fmt.allocPrint(allocator, "version {s} -> {s}", .{ old, version });
        defer allocator.free(note);
        try report(io, .update, config_mod.path, note);
    }
    if (is_name_broken) {
        const note = try std.fmt.allocPrint(allocator, "broken repository_name -> {s}", .{directory_name});
        defer allocator.free(note);
        try report(io, .update, config_mod.path, note);
    }
    if (dry_run) return;

    var lk = try lock_mod.Lock.acquire(io, config_mod.lock_path);
    defer lk.release();
    var latest = try config_mod.read(allocator, io, config_mod.path);
    defer latest.deinit(allocator);
    try config_mod.replace(allocator, &latest.version, version);
    if (needsName(latest.repository_name, directory_name)) {
        try config_mod.replace(allocator, &latest.repository_name, directory_name);
    }
    try config_mod.write(io, config_mod.path, latest);
}

fn needsName(repository_name: []const u8, directory_name: []const u8) bool {
    return !std.unicode.utf8ValidateSlice(repository_name) and std.unicode.utf8ValidateSlice(directory_name);
}

// ── Registration ───────────────────────────────────────────────────

/// The registration of this project in the global config, checked but not written.
pub const Registering = struct {
    dirs: global_config.Dirs,
    registration: global_config.Registration,
    /// Null if the config has it already, by the same name.
    action: ?Action,

    /// Fails if the name cannot be used. `name`: from --name, else the
    /// registered name, else from the repository name. Run in the project's root.
    pub fn prepare(arena: Allocator, io: Io, environ: *const std.process.Environ.Map, name: ?[]const u8, repository_name: []const u8) !Registering {
        const dirs = try global_config.Dirs.fromEnviron(arena, environ);
        const config = try readGlobal(arena, io, dirs);
        const root = try global_config.currentRoot(arena, io);
        const registered = config.findByPath(root);
        const chosen = name orelse if (registered) |i| config.projects[i].name else try global_config.defaultName(arena, repository_name);
        if (global_config.checkName(chosen)) |reason| cli.fail(io, "cannot name the project {s}: {s}", .{ chosen, reason });
        const clash = try arena.create([]const u8);
        const registering: Registering = .{
            .dirs = dirs,
            .registration = .{ .root = root, .name = chosen, .clash = clash },
            .action = if (registered == null) .create else .update,
        };
        registering.registration.check(config) catch |err| return registering.fail(io, err);
        if (registering.registration.isDone(config)) return .{ .dirs = dirs, .registration = registering.registration, .action = null };
        return registering;
    }

    pub fn finish(registering: Registering, arena: Allocator, io: Io, dry_run: bool) !void {
        const action = registering.action orelse return;
        const note = try std.fmt.allocPrint(arena, "project {s}", .{registering.registration.name});
        try report(io, action, try registering.dirs.configPath(arena), note);
        if (dry_run) return;
        global_config.update(arena, io, registering.dirs, registering.registration) catch |err| switch (err) {
            error.InvalidConfig => failInvalid(arena, io, registering.dirs),
            else => return registering.fail(io, err),
        };
    }

    fn fail(registering: Registering, io: Io, err: anyerror) anyerror {
        switch (err) {
            error.NameTaken => cli.fail(
                io,
                "the project {s} has the same name in URLs as {s}: choose another name with --name",
                .{ registering.registration.clash.*, registering.registration.name },
            ),
            error.ConfigLocked => cli.fail(io, "another lh is changing the global config: try again", .{}),
            else => return err,
        }
    }
};

/// The global config. Fails if it cannot be read.
pub fn readGlobal(arena: Allocator, io: Io, dirs: global_config.Dirs) !global_config.Config {
    return global_config.read(arena, io, dirs) catch |err| switch (err) {
        error.InvalidConfig => failInvalid(arena, io, dirs),
        else => return err,
    };
}

fn failInvalid(arena: Allocator, io: Io, dirs: global_config.Dirs) noreturn {
    const path = dirs.configPath(arena) catch "the global config";
    cli.fail(io, "{s} is not valid: fix or delete it", .{path});
}

fn report(io: Io, action: Action, path: []const u8, note: []const u8) !void {
    try cli.report(io, @tagName(action), path, note);
}
