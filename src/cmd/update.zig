const std = @import("std");
const Io = std.Io;
const cli = @import("../lib/cli.zig");
const Exclude = @import("../lib/exclude.zig").Exclude;
const files = @import("../lib/files.zig");
const global_config = @import("../lib/global_config.zig");
const paths = @import("../lib/paths.zig");
const config_mod = @import("../lib/config.zig");
const db_path = @import("../lib/db.zig").db_path;
const lock_mod = @import("../lib/lock.zig");
const migrate = @import("../lib/migrate.zig");
const version = @import("build_options").version;

const Allocator = std.mem.Allocator;

// Embedded resources
pub const hooks_template = @embedFile("../resources/hooks.json");
const review_cmd_template = @embedFile("../resources/lh-review.md");
const issue_cmd_template = @embedFile("../resources/lh-issue.md");
const status_cmd_template = @embedFile("../resources/lh-status.md");
const work_cmd_template = @embedFile("../resources/lh-work.md");
pub const prompts_template = @embedFile("../resources/claude-md-section.md");
const check_deny_script = @embedFile("../resources/check-deny.sh");
const log_permission_script = @embedFile("../resources/log-permission.sh");

pub const settings_path = ".claude/settings.local.json";
pub const commands_dir = ".claude/commands";
const hook_scripts_dir = paths.localhub_dir ++ "/hooks";
pub const claude_md_path = "CLAUDE.local.md";
pub const prompts_marker = "## localhub";
pub const new_suffix = ".lh-new";

/// Hashes of the files as lh last wrote them, to tell user edits from old versions.
pub const installed_record_path = paths.localhub_dir ++ "/installed-files";

/// Directories under .localhub/ that every command expects.
pub const data_dirs = [_][]const u8{
    paths.localhub_dir ++ "/memory",
    paths.localhub_dir ++ "/tmp",
    paths.localhub_dir ++ "/cache",
};

/// Files lh owns. A copy the user edited is kept; the new version goes next to it.
pub const ManagedFile = struct {
    path: []const u8,
    content: []const u8,
    mode: std.posix.mode_t,
};

pub const managed_files = [_]ManagedFile{
    .{ .path = commands_dir ++ "/lh-review.md", .content = review_cmd_template, .mode = 0o644 },
    .{ .path = commands_dir ++ "/lh-issue.md", .content = issue_cmd_template, .mode = 0o644 },
    .{ .path = commands_dir ++ "/lh-status.md", .content = status_cmd_template, .mode = 0o644 },
    .{ .path = commands_dir ++ "/lh-work.md", .content = work_cmd_template, .mode = 0o644 },
    .{ .path = hook_scripts_dir ++ "/check-deny.sh", .content = check_deny_script, .mode = 0o755 },
    .{ .path = hook_scripts_dir ++ "/log-permission.sh", .content = log_permission_script, .mode = 0o755 },
};

/// Everything update writes stays out of commits.
pub const excluded_patterns = [_][]const u8{
    "/" ++ paths.localhub_dir ++ "/",
    "/" ++ claude_md_path,
    "/" ++ claude_md_path ++ new_suffix,
    "/" ++ settings_path,
    "/" ++ settings_path ++ new_suffix,
    "/" ++ commands_dir ++ "/lh-*.md",
    "/" ++ commands_dir ++ "/lh-*.md" ++ new_suffix,
    worktrees_pattern,
};

/// Worktrees made by `lh issue start --worktree`.
pub const worktrees_pattern = "/" ++ paths.worktrees_dir ++ "/";

/// Hook commands that only older versions registered.
pub const legacy_hook_commands = [_][]const u8{
    "lh review-watch record",
    "lh review-watch check",
    "$CLAUDE_PROJECT_DIR/.claude/hooks/check-deny.sh",
    "$CLAUDE_PROJECT_DIR/.claude/hooks/log-permission.sh",
};

/// Files older versions wrote to places that get committed.
const legacy_files = [_][]const u8{
    ".claude/hooks/check-deny.sh",
    ".claude/hooks/log-permission.sh",
    ".claude/hooks/permission.log",
};

const Action = enum {
    create,
    update,
    unchanged,
    /// The user's copy is kept; the new version is written with new_suffix.
    keep,
    merge,
    append,
};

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
    try registering.finish(arena, io, dry_run);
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

/// Print one line per file and, unless dry_run, write the changes.
pub fn apply(allocator: std.mem.Allocator, io: Io, dry_run: bool) !void {
    // Data directories
    var missing_dirs: usize = 0;
    for (data_dirs) |dir| {
        if (files.exists(io, dir)) continue;
        missing_dirs += 1;
        if (!dry_run) try Io.Dir.cwd().createDirPath(io, dir);
    }
    if (missing_dirs > 0) try report(io, .create, paths.localhub_dir ++ "/", "data directories");

    try updateConfig(allocator, io, dry_run);

    // Managed files
    const installed = try files.readOptional(io, allocator, installed_record_path, 1 << 20) orelse try allocator.dupe(u8, "");
    defer allocator.free(installed);

    var record: std.ArrayList(u8) = .empty;
    defer record.deinit(allocator);

    for (managed_files) |m| {
        const action = try planManaged(allocator, io, m, installed);
        try report(io, action, m.path, if (action == .keep) "edited; new version saved as " ++ new_suffix else "");
        if (!dry_run) try applyManaged(allocator, io, m, action);

        // Record what lh wrote; for a kept file, keep the previous record.
        const hash = if (action == .keep) recordedHash(installed, m.path) else &hashHex(m.content);
        if (hash) |h| try record.print(allocator, "{s} {s}\n", .{ h, m.path });
    }
    // installed-files is written after CLAUDE.local.md below adds its record.

    // settings.local.json
    const settings = try planSettings(allocator, io);
    defer allocator.free(settings.content);
    try report(io, settings.action, settings_path, switch (settings.action) {
        .keep => "could not parse; lh hooks saved as " ++ settings_path ++ new_suffix,
        .merge => "lh hooks and Bash(lh:*) merged; other settings kept",
        else => "",
    });
    if (!dry_run) switch (settings.action) {
        .create, .merge => {
            try Io.Dir.cwd().createDirPath(io, ".claude");
            try files.writeAtomic(io, settings_path, settings.content);
        },
        .keep => try Io.Dir.cwd().writeFile(io, .{ .sub_path = settings_path ++ new_suffix, .data = settings.content }),
        else => {},
    };

    // CLAUDE.local.md
    const prompts = try planPrompts(allocator, io, installed);
    defer allocator.free(prompts.content);
    try report(io, prompts.action, claude_md_path, switch (prompts.action) {
        .append => prompts_marker ++ " section",
        .update => prompts_marker ++ " section replaced",
        .keep => prompts_marker ++ " section edited; new version saved as " ++ claude_md_path ++ new_suffix,
        else => "",
    });
    if (!dry_run) switch (prompts.action) {
        .create => try Io.Dir.cwd().writeFile(io, .{ .sub_path = claude_md_path, .data = prompts.content, .flags = .{ .exclusive = true } }),
        .append, .update => try files.writeAtomic(io, claude_md_path, prompts.content),
        .keep => try Io.Dir.cwd().writeFile(io, .{ .sub_path = claude_md_path ++ new_suffix, .data = prompts.content }),
        else => {},
    };
    const prompts_hash = if (prompts.action == .keep) recordedHash(installed, prompts_record_key) else &sectionHash(prompts_template);
    if (prompts_hash) |h| try record.print(allocator, "{s} {s}\n", .{ h, prompts_record_key });
    if (!dry_run) try files.writeAtomic(io, installed_record_path, record.items);

    // .git/info/exclude
    const exclude = try Exclude.read(allocator, io);
    defer exclude.deinit(allocator);
    const missing_patterns = exclude.countMissing(&excluded_patterns);
    try report(io, if (missing_patterns > 0) .append else .unchanged, exclude.path, if (missing_patterns > 0) "paths above, so they are never committed" else "");
    if (!dry_run) try exclude.addMissing(allocator, io, &excluded_patterns);

    try reportLegacy(allocator, io);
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
    if (note.len == 0) {
        try cli.print(io, "  {s: <10} {s}\n", .{ @tagName(action), path });
    } else {
        try cli.print(io, "  {s: <10} {s} ({s})\n", .{ @tagName(action), path, note });
    }
}

// ── Managed files ──────────────────────────────────────────────────

fn planManaged(allocator: std.mem.Allocator, io: Io, m: ManagedFile, installed: []const u8) !Action {
    const existing = try files.readOptional(io, allocator, m.path, 1 << 20) orelse return .create;
    defer allocator.free(existing);

    if (std.mem.eql(u8, existing, m.content)) return .unchanged;
    return if (writtenByLh(m, existing, installed)) .update else .keep;
}

/// SHA-256 of the slash commands lh wrote before it kept a record of its files.
const legacy_command_hashes = [_]struct { path: []const u8, hash: *const [64]u8 }{
    .{ .path = commands_dir ++ "/lh-review.md", .hash = "4a578e30d3c523637961909fba4435a27c4fd34b248c81e3ef3de4e00a09ec93" },
    .{ .path = commands_dir ++ "/lh-issue.md", .hash = "374b224443e27a3f1546950b68fb34027f74e7e7530facaa281d528d19e76110" },
    .{ .path = commands_dir ++ "/lh-issue.md", .hash = "dee8d94cb267f764729be072221c85d9a13bbce27a02a8b0b66b21da539d2eea" },
    .{ .path = commands_dir ++ "/lh-work.md", .hash = "824748adced20e3f45a0136db5fd3bc9c168db4a172d8f4a065159c1dc9b2d70" },
};

/// Whether the user has left the file as lh wrote it: it matches the current
/// version, the hash lh recorded, or (with no record) what an older lh wrote.
pub fn writtenByLh(m: ManagedFile, existing: []const u8, installed: []const u8) bool {
    if (std.mem.eql(u8, existing, m.content)) return true;
    const hash = hashHex(existing);
    if (recordedHash(installed, m.path)) |recorded| return std.mem.eql(u8, &hash, recorded);
    for (legacy_command_hashes) |legacy| {
        if (std.mem.eql(u8, m.path, legacy.path) and std.mem.eql(u8, &hash, legacy.hash)) return true;
    }
    return false;
}

fn applyManaged(allocator: std.mem.Allocator, io: Io, m: ManagedFile, action: Action) !void {
    const new_path = try std.mem.concat(allocator, u8, &.{ m.path, new_suffix });
    defer allocator.free(new_path);
    switch (action) {
        .create => try writeWithMode(io, m.path, m.content, m.mode),
        .update => {
            try writeWithMode(io, m.path, m.content, m.mode);
            // Left from when the file was taken for an edited one.
            if (files.exists(io, new_path)) try Io.Dir.cwd().deleteFile(io, new_path);
        },
        .keep => try writeWithMode(io, new_path, m.content, m.mode),
        else => {},
    }
}

fn writeWithMode(io: Io, path: []const u8, content: []const u8, mode: std.posix.mode_t) !void {
    if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
    var af = try Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true, .permissions = .fromMode(mode) });
    defer af.deinit(io);
    try af.file.writeStreamingAll(io, content);
    try af.replace(io);
}

pub fn hashHex(content: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(content, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

/// Hash recorded for path in the "<hash> <path>" lines of the record.
pub fn recordedHash(record: []const u8, path: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, record, '\n');
    while (lines.next()) |line| {
        const space = std.mem.findScalar(u8, line, ' ') orelse continue;
        if (std.mem.eql(u8, line[space + 1 ..], path)) return line[0..space];
    }
    return null;
}

// ── settings.local.json ────────────────────────────────────────────

const SettingsPlan = struct {
    action: Action,
    /// What to write: the merged settings, or the template for create and keep.
    content: []u8,
};

fn planSettings(allocator: std.mem.Allocator, io: Io) !SettingsPlan {
    const existing = try files.readOptional(io, allocator, settings_path, 1 << 20) orelse
        return .{ .action = .create, .content = try allocator.dupe(u8, hooks_template) };
    defer allocator.free(existing);

    var parsed = std.json.parseFromSlice(std.json.Value, allocator, existing, .{}) catch
        return .{ .action = .keep, .content = try allocator.dupe(u8, hooks_template) };
    defer parsed.deinit();
    if (parsed.value != .object) return .{ .action = .keep, .content = try allocator.dupe(u8, hooks_template) };

    var tmpl_parsed = try std.json.parseFromSlice(std.json.Value, allocator, hooks_template, .{});
    defer tmpl_parsed.deinit();

    if (!try mergeSettingsJson(parsed.arena.allocator(), &parsed.value, tmpl_parsed.value)) {
        return .{ .action = .unchanged, .content = try allocator.dupe(u8, "") };
    }

    const output = try std.json.Stringify.valueAlloc(allocator, parsed.value, .{ .whitespace = .indent_2 });
    defer allocator.free(output);
    return .{ .action = .merge, .content = try std.mem.concat(allocator, u8, &.{ output, "\n" }) };
}

// ── CLAUDE.local.md ────────────────────────────────────────────────

/// Key of the localhub section in installed-files.
pub const prompts_record_key = claude_md_path ++ "#localhub";

const PromptsPlan = struct {
    action: Action,
    /// The whole new CLAUDE.local.md, or the section alone for create and keep.
    content: []u8,
};

/// The section is lh's while it matches what lh last wrote; an edited section is kept.
fn planPrompts(allocator: std.mem.Allocator, io: Io, installed: []const u8) !PromptsPlan {
    const existing = try files.readOptional(io, allocator, claude_md_path, 1 << 20) orelse
        return .{ .action = .create, .content = try allocator.dupe(u8, prompts_template) };
    defer allocator.free(existing);

    const section = findSection(existing) orelse {
        const separator: []const u8 = if (existing.len == 0) "" else if (existing[existing.len - 1] != '\n') "\n\n" else "\n";
        return .{ .action = .append, .content = try std.mem.concat(allocator, u8, &.{ existing, separator, prompts_template }) };
    };

    const current = existing[section.start..section.end];
    if (std.mem.eql(u8, &sectionHash(current), &sectionHash(prompts_template))) {
        return .{ .action = .unchanged, .content = try allocator.dupe(u8, "") };
    }
    if (!sectionWrittenByLh(current, installed)) {
        return .{ .action = .keep, .content = try allocator.dupe(u8, prompts_template) };
    }

    const after = existing[section.end..];
    const gap: []const u8 = if (after.len > 0) "\n" else "";
    return .{ .action = .update, .content = try std.mem.concat(allocator, u8, &.{
        existing[0..section.start],
        std.mem.trimEnd(u8, prompts_template, "\n"),
        "\n",
        gap,
        after,
    }) };
}

/// sectionHash of the sections lh 0.1.1 and earlier wrote. Those versions
/// recorded no hash for the section, so one that matches is still lh's own.
const legacy_section_hashes = [_]*const [64]u8{
    "6e30ce7ca438c2cad4bfbbe6df813f526703cc663e4214a39462fe3f7197269d",
    "9c7fd7d33647ed6bdc7dc10a6b86d3bd814d68eab7955f3119fc824c3a0b95b6",
};

/// Whether the user has left the section as lh wrote it: it matches the
/// current template, the hash lh recorded, or (with no record) a section an
/// older lh wrote.
pub fn sectionWrittenByLh(section: []const u8, installed: []const u8) bool {
    const hash = sectionHash(section);
    if (std.mem.eql(u8, &hash, &sectionHash(prompts_template))) return true;
    if (recordedHash(installed, prompts_record_key)) |recorded| return std.mem.eql(u8, &hash, recorded);
    for (legacy_section_hashes) |legacy| {
        if (std.mem.eql(u8, &hash, legacy)) return true;
    }
    return false;
}

test sectionWrittenByLh {
    const mine = "## localhub ワークフロー\n\nmy own words\n";
    try std.testing.expect(sectionWrittenByLh(prompts_template, ""));
    try std.testing.expect(!sectionWrittenByLh(mine, ""));
    const record = try std.fmt.allocPrint(std.testing.allocator, "{s} {s}\n", .{ &sectionHash(mine), prompts_record_key });
    defer std.testing.allocator.free(record);
    try std.testing.expect(sectionWrittenByLh(mine, record));
    // With a record, only the recorded hash counts, not the older sections.
    try std.testing.expect(!sectionWrittenByLh("## localhub\nold\n", record));
}

/// Hash of a section, ignoring surrounding blank lines.
pub fn sectionHash(section: []const u8) [64]u8 {
    return hashHex(std.mem.trim(u8, section, " \t\r\n"));
}

pub const Range = struct { start: usize, end: usize };

/// From the "## localhub" heading line to the next heading of level 1 or 2.
pub fn findSection(content: []const u8) ?Range {
    const start = if (std.mem.startsWith(u8, content, prompts_marker))
        0
    else
        (std.mem.find(u8, content, "\n" ++ prompts_marker) orelse return null) + 1;

    var pos = start + prompts_marker.len;
    while (std.mem.findScalarPos(u8, content, pos, '\n')) |nl| {
        const line = content[nl + 1 ..];
        if (std.mem.startsWith(u8, line, "# ") or std.mem.startsWith(u8, line, "## ")) {
            return .{ .start = start, .end = nl + 1 };
        }
        pos = nl + 1;
    }
    return .{ .start = start, .end = content.len };
}

test findSection {
    const doc = "# Mine\n\nnotes\n\n## localhub ワークフロー\n\n### a\nx\n## Other\ny\n";
    const r = findSection(doc) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.startsWith(u8, doc[r.start..], "## localhub"));
    try std.testing.expect(std.mem.startsWith(u8, doc[r.end..], "## Other"));
    try std.testing.expect(findSection("no section\n") == null);
}

// ── Leftovers from older versions ──────────────────────────────────

/// List leftovers from older versions; the user decides whether to delete them.
pub fn reportLegacy(allocator: std.mem.Allocator, io: Io) !void {
    var found: std.ArrayList(u8) = .empty;
    defer found.deinit(allocator);

    for (legacy_files) |path| {
        if (!files.exists(io, path)) continue;
        try found.print(allocator, "    {s}\n", .{path});
    }

    if (try files.readOptional(io, allocator, "CLAUDE.md", 1 << 20)) |content| {
        defer allocator.free(content);
        if (std.mem.find(u8, content, prompts_marker) != null) {
            try found.appendSlice(allocator, "    CLAUDE.md (" ++ prompts_marker ++ " section)\n");
        }
    }

    if (try files.readOptional(io, allocator, ".gitignore", 1 << 20)) |content| {
        defer allocator.free(content);
        if (std.mem.find(u8, content, paths.localhub_dir ++ "/") != null) {
            try found.appendSlice(allocator, "    .gitignore (" ++ paths.localhub_dir ++ "/ entry)\n");
        }
    }

    if (found.items.len == 0) return;
    try cli.write(io, "\nLeft by an older version of lh and no longer used (safe to remove):\n");
    try cli.write(io, found.items);
}

// ── JSON merge helpers ─────────────────────────────────────────────

/// Merge the template's permissions and hooks into existing. Returns whether anything changed.
fn mergeSettingsJson(allocator: std.mem.Allocator, existing: *std.json.Value, template: std.json.Value) !bool {
    if (existing.* != .object or template != .object) return false;
    var changed = false;

    if (template.object.get("permissions")) |tmpl_perms| {
        if (tmpl_perms == .object) {
            if (tmpl_perms.object.get("allow")) |tmpl_allow| {
                if (tmpl_allow == .array) {
                    changed = try mergePermAllow(allocator, &existing.object, tmpl_allow.array) or changed;
                }
            }
        }
    }

    if (template.object.get("hooks")) |tmpl_hooks| {
        if (tmpl_hooks == .object) {
            changed = try mergeHooksObj(allocator, &existing.object, tmpl_hooks.object) or changed;
        }
    }
    return changed;
}

fn mergePermAllow(
    allocator: std.mem.Allocator,
    root: *std.json.ObjectMap,
    tmpl_arr: std.json.Array,
) !bool {
    const gop_perms = try root.getOrPut(allocator, "permissions");
    if (!gop_perms.found_existing) {
        gop_perms.value_ptr.* = .{ .object = .empty };
    }
    if (gop_perms.value_ptr.* != .object) return false;

    const gop_allow = try gop_perms.value_ptr.object.getOrPut(allocator, "allow");
    if (!gop_allow.found_existing) {
        gop_allow.value_ptr.* = .{ .array = std.json.Array.init(allocator) };
    }
    if (gop_allow.value_ptr.* != .array) return false;

    var changed = false;
    for (tmpl_arr.items) |item| {
        if (item != .string) continue;
        if (!arrayContainsString(&gop_allow.value_ptr.array, item.string)) {
            try gop_allow.value_ptr.array.append(item);
            changed = true;
        }
    }
    return changed;
}

fn mergeHooksObj(
    allocator: std.mem.Allocator,
    root: *std.json.ObjectMap,
    tmpl_hooks: std.json.ObjectMap,
) !bool {
    const gop_hooks = try root.getOrPut(allocator, "hooks");
    if (!gop_hooks.found_existing) {
        gop_hooks.value_ptr.* = .{ .object = .empty };
    }
    if (gop_hooks.value_ptr.* != .object) return false;

    var changed = false;
    var iter = tmpl_hooks.iterator();
    while (iter.next()) |entry| {
        const event_name = entry.key_ptr.*;
        if (entry.value_ptr.* != .array) continue;
        const tmpl_hooks_arr = entry.value_ptr.array;

        const gop_event = try gop_hooks.value_ptr.object.getOrPut(allocator, event_name);
        if (!gop_event.found_existing) {
            gop_event.value_ptr.* = .{ .array = std.json.Array.init(allocator) };
        }
        if (gop_event.value_ptr.* != .array) continue;

        // Remove old-format entries (no "hooks" array = invalid in new Claude Code)
        changed = removeOldFormatEntries(&gop_event.value_ptr.array) or changed;
        changed = removeLegacyHooks(&gop_event.value_ptr.array) or changed;

        for (tmpl_hooks_arr.items) |hook_entry| {
            if (!hookEntryExists(&gop_event.value_ptr.array, hook_entry)) {
                try gop_event.value_ptr.array.append(hook_entry);
                changed = true;
            }
        }
    }
    return changed;
}

fn removeOldFormatEntries(arr: *std.json.Array) bool {
    // Remove entries that have "command" at top level but no "hooks" array
    // (old format that Claude Code no longer accepts)
    var removed = false;
    var i: usize = 0;
    while (i < arr.items.len) {
        const item = arr.items[i];
        if (item == .object and item.object.get("hooks") == null and item.object.get("command") != null) {
            _ = arr.orderedRemove(i);
            removed = true;
        } else {
            i += 1;
        }
    }
    return removed;
}

fn removeLegacyHooks(arr: *std.json.Array) bool {
    var removed = false;
    var i: usize = 0;
    while (i < arr.items.len) {
        const group = arr.items[i];
        const inner = if (group == .object) group.object.getPtr("hooks") else null;
        if (inner) |hooks| {
            if (hooks.* == .array) {
                var j: usize = 0;
                while (j < hooks.array.items.len) {
                    if (isLegacyHook(hooks.array.items[j])) {
                        _ = hooks.array.orderedRemove(j);
                        removed = true;
                    } else {
                        j += 1;
                    }
                }
                if (hooks.array.items.len == 0) {
                    _ = arr.orderedRemove(i);
                    continue;
                }
            }
        }
        i += 1;
    }
    return removed;
}

fn isLegacyHook(hook: std.json.Value) bool {
    if (hook != .object) return false;
    const cmd = hook.object.get("command") orelse return false;
    if (cmd != .string) return false;
    for (legacy_hook_commands) |legacy| {
        if (std.mem.eql(u8, cmd.string, legacy)) return true;
    }
    return false;
}

fn arrayContainsString(arr: *const std.json.Array, needle: []const u8) bool {
    for (arr.items) |item| {
        if (item == .string and std.mem.eql(u8, item.string, needle)) return true;
    }
    return false;
}

fn hookEntryExists(arr: *const std.json.Array, hook: std.json.Value) bool {
    if (hook != .object) return false;

    // New format: matcher group with inner hooks array
    const inner_hooks = hook.object.get("hooks") orelse return false;
    if (inner_hooks != .array) return false;

    for (inner_hooks.array.items) |inner| {
        if (inner != .object) continue;
        const cmd = inner.object.get("command") orelse continue;
        if (cmd != .string) continue;

        // Check if this command already exists in any existing matcher group
        for (arr.items) |existing_group| {
            if (existing_group != .object) continue;
            const existing_inner = existing_group.object.get("hooks") orelse continue;
            if (existing_inner != .array) continue;
            for (existing_inner.array.items) |existing_hook| {
                if (existing_hook != .object) continue;
                const existing_cmd = existing_hook.object.get("command") orelse continue;
                if (existing_cmd == .string and std.mem.eql(u8, existing_cmd.string, cmd.string)) return true;
            }
        }
    }

    return false;
}

test recordedHash {
    const record = "aaa .claude/commands/lh-review.md\nbbb .localhub/hooks/check-deny.sh\n";
    try std.testing.expectEqualStrings("bbb", recordedHash(record, ".localhub/hooks/check-deny.sh") orelse return error.TestUnexpectedResult);
    try std.testing.expect(recordedHash(record, "other") == null);
}
