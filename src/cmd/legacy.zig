//! What older versions of lh wrote in the project outside .localhub/, and the
//! worktrees they put in .lh-worktrees/. `lh update` cleans them up; files the
//! user edited are kept and listed.

const std = @import("std");
const Io = std.Io;
const claude = @import("../lib/claude.zig");
const cli = @import("../lib/cli.zig");
const db_mod = @import("../lib/db.zig");
const Exclude = @import("../lib/exclude.zig").Exclude;
const files = @import("../lib/files.zig");
const git = @import("../lib/git.zig");
const paths = @import("../lib/paths.zig");

const Allocator = std.mem.Allocator;

const commands_dir = ".claude/commands";
const hooks_dir = paths.localhub_dir ++ "/hooks";
const settings_path = claude.Place.project.settings;
const claude_md_path = "CLAUDE.local.md";
const section_marker = "## localhub";
/// Key of the localhub section in the record.
const section_key = claude_md_path ++ "#localhub";
const old_worktrees_dir = ".lh-worktrees";
const old_permission_log = hooks_dir ++ "/permission.log";
const permission_log = @import("log_permission.zig").log_path;

/// A file an older lh wrote, with the SHA-256 of each version it wrote.
const OldFile = struct { path: []const u8, hashes: []const *const [64]u8 };

const old_commands = [_]OldFile{
    .{ .path = commands_dir ++ "/lh-review.md", .hashes = &.{
        "940dcd59d13071af9a1783bfea79ee527c106201f2cc95daffe2af061e602efd",
        "4a578e30d3c523637961909fba4435a27c4fd34b248c81e3ef3de4e00a09ec93",
    } },
    .{ .path = commands_dir ++ "/lh-issue.md", .hashes = &.{
        "d7bc313996b7ed9f275b823519094998efe0780f06cb36257e52922efd4485a8",
        "374b224443e27a3f1546950b68fb34027f74e7e7530facaa281d528d19e76110",
        "dee8d94cb267f764729be072221c85d9a13bbce27a02a8b0b66b21da539d2eea",
    } },
    .{ .path = commands_dir ++ "/lh-status.md", .hashes = &.{
        "2341734b6c7a7a411e9a40b0200eb557ed93fca70658470454bf51998c21b07e",
    } },
    .{ .path = commands_dir ++ "/lh-work.md", .hashes = &.{
        "58a51bb2fffc99cbd619ebed13cd98755658a9dd6e6883fc53e4f82675ea8a57",
        "824748adced20e3f45a0136db5fd3bc9c168db4a172d8f4a065159c1dc9b2d70",
    } },
};

const old_hook_scripts = [_]OldFile{
    .{ .path = hooks_dir ++ "/check-deny.sh", .hashes = &.{
        "f944942726a1c2123a74ba48698be0642d87a37302be48ec5ae68af9ec1a54d3",
    } },
    .{ .path = hooks_dir ++ "/log-permission.sh", .hashes = &.{
        "45a88939e230b2ee5ed1faacb9ade27392170ef1d846e5353011ad9bc697ebfe",
    } },
};

/// sectionHash of the "## localhub" sections older versions wrote.
const old_section_hashes = [_]*const [64]u8{
    "c5dbc047e05677cd802f5fe77f839a967ad8b6577803f30e98f14a3d9f893f08",
    "6e30ce7ca438c2cad4bfbbe6df813f526703cc663e4214a39462fe3f7197269d",
    "9c7fd7d33647ed6bdc7dc10a6b86d3bd814d68eab7955f3119fc824c3a0b95b6",
};

/// Hooks that ran the scripts in .localhub/hooks/.
const script_hook_commands = [_][]const u8{
    "$CLAUDE_PROJECT_DIR/" ++ hooks_dir ++ "/check-deny.sh",
    "$CLAUDE_PROJECT_DIR/" ++ hooks_dir ++ "/log-permission.sh",
};

/// The lines older versions added to .git/info/exclude, each with the files it
/// keeps out of git. A line stays while one of them is left.
const exclude_lines = [_]struct { pattern: []const u8, covers: []const []const u8 }{
    .{ .pattern = "/" ++ paths.localhub_dir ++ "/", .covers = &.{} },
    .{ .pattern = "/" ++ claude_md_path, .covers = &.{claude_md_path} },
    .{ .pattern = "/" ++ claude_md_path ++ claude.new_suffix, .covers = &.{} },
    .{ .pattern = "/" ++ settings_path, .covers = &.{settings_path} },
    .{ .pattern = "/" ++ settings_path ++ claude.new_suffix, .covers = &.{settings_path ++ claude.new_suffix} },
    .{ .pattern = "/" ++ commands_dir ++ "/lh-*.md", .covers = &.{
        old_commands[0].path, old_commands[1].path, old_commands[2].path, old_commands[3].path,
    } },
    .{ .pattern = "/" ++ commands_dir ++ "/lh-*.md" ++ claude.new_suffix, .covers = &.{} },
    .{ .pattern = "/" ++ old_worktrees_dir ++ "/", .covers = &.{old_worktrees_dir} },
};

/// Files that older versions wrote and no longer use, left for the user to delete.
const unused_files = [_][]const u8{
    ".claude/hooks/check-deny.sh",
    ".claude/hooks/log-permission.sh",
    ".claude/hooks/permission.log",
};

/// The paths that stay after the clean-up, which the exclude lines cover.
const Left = std.ArrayList([]const u8);

pub const Options = struct { dry_run: bool, move_worktrees: bool = true };

pub fn cleanUp(gpa: Allocator, arena: Allocator, io: Io, options: Options) !void {
    const dry_run = options.dry_run;
    var record = try files.readOptional(io, arena, claude.Place.project.record, 1 << 20) orelse "";
    const original_record = record;
    var left: Left = .empty;

    for (old_commands ++ old_hook_scripts) |old| try removeOld(arena, io, old, &record, &left, dry_run);
    try movePermissionLog(io, dry_run);
    try removeSection(arena, io, &record, &left, dry_run);
    try removeScriptHooks(arena, io, &left, dry_run);
    if (options.move_worktrees) {
        try moveWorktrees(gpa, arena, io, &left, dry_run);
    } else if (files.exists(io, old_worktrees_dir)) {
        try left.append(arena, old_worktrees_dir);
    }
    if (!dry_run) {
        for ([_][]const u8{ commands_dir, hooks_dir, ".claude", old_worktrees_dir }) |dir| deleteEmptyDir(io, dir);
        if (!std.mem.eql(u8, record, original_record)) try claude.saveRecord(io, claude.Place.project.record, record);
    }
    try cleanExclude(arena, io, left.items, dry_run);
    try reportUnused(arena, io);
}

fn report(io: Io, action: []const u8, path: []const u8, note: []const u8) !void {
    try cli.report(io, action, path, note);
}

fn deleteEmptyDir(io: Io, path: []const u8) void {
    Io.Dir.cwd().deleteDir(io, path) catch {};
}

/// Deletes the file at `path` if it is there.
fn removeIfThere(io: Io, path: []const u8, dry_run: bool) !void {
    if (!files.exists(io, path)) return;
    try report(io, "remove", path, "");
    if (!dry_run) try Io.Dir.cwd().deleteFile(io, path);
}

// ---- Slash commands and hook scripts ----

fn removeOld(arena: Allocator, io: Io, old: OldFile, record: *[]const u8, left: *Left, dry_run: bool) !void {
    try removeIfThere(io, try std.mem.concat(arena, u8, &.{ old.path, claude.new_suffix }), dry_run);
    const existing = try files.readOptional(io, arena, old.path, 1 << 20) orelse return;
    if (!isOld(old, existing, record.*)) {
        try report(io, "keep", old.path, "edited; lh no longer uses it");
        return left.append(arena, old.path);
    }
    try report(io, "remove", old.path, "");
    if (!dry_run) try Io.Dir.cwd().deleteFile(io, old.path);
    record.* = try claude.withRecord(arena, record.*, old.path, null);
}

/// Whether the file is as lh wrote it: the hash lh recorded, or with no record,
/// a version lh wrote.
fn isOld(old: OldFile, existing: []const u8, record: []const u8) bool {
    const hash = claude.hashHex(existing);
    if (claude.recordedHash(record, old.path)) |recorded| return std.mem.eql(u8, &hash, recorded);
    for (old.hashes) |h| {
        if (std.mem.eql(u8, &hash, h)) return true;
    }
    return false;
}

fn movePermissionLog(io: Io, dry_run: bool) !void {
    if (!files.exists(io, old_permission_log) or files.exists(io, permission_log)) return;
    try report(io, "move", old_permission_log, "to " ++ permission_log);
    if (!dry_run) try Io.Dir.cwd().rename(old_permission_log, Io.Dir.cwd(), permission_log, io);
}

// ---- CLAUDE.local.md ----

fn removeSection(arena: Allocator, io: Io, record: *[]const u8, left: *Left, dry_run: bool) !void {
    try removeIfThere(io, claude_md_path ++ claude.new_suffix, dry_run);
    const content = try files.readOptional(io, arena, claude_md_path, 1 << 20) orelse return;
    const section = findSection(content) orelse return left.append(arena, claude_md_path);
    if (!sectionIsOld(content[section.start..section.end], record.*)) {
        try report(io, "keep", claude_md_path, section_marker ++ " section edited; remove it by hand");
        return left.append(arena, claude_md_path);
    }
    record.* = try claude.withRecord(arena, record.*, section_key, null);

    const ws = " \t\r\n";
    const before = std.mem.trimEnd(u8, content[0..section.start], ws);
    const after = content[section.end..];
    if (before.len == 0 and std.mem.trim(u8, after, ws).len == 0) {
        try report(io, "remove", claude_md_path, "only the " ++ section_marker ++ " section was in it");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, claude_md_path);
        return;
    }
    const rest = if (before.len == 0)
        after
    else if (after.len == 0)
        try std.mem.concat(arena, u8, &.{ before, "\n" })
    else
        try std.mem.concat(arena, u8, &.{ before, "\n\n", after });
    try report(io, "edit", claude_md_path, section_marker ++ " section removed");
    if (!dry_run) try files.writeAtomic(io, claude_md_path, rest);
    try left.append(arena, claude_md_path);
}

fn sectionIsOld(section: []const u8, record: []const u8) bool {
    const hash = sectionHash(section);
    if (claude.recordedHash(record, section_key)) |recorded| return std.mem.eql(u8, &hash, recorded);
    for (old_section_hashes) |old| {
        if (std.mem.eql(u8, &hash, old)) return true;
    }
    return false;
}

/// Hash of a section, ignoring surrounding blank lines.
fn sectionHash(section: []const u8) [64]u8 {
    return claude.hashHex(std.mem.trim(u8, section, " \t\r\n"));
}

const Range = struct { start: usize, end: usize };

/// From the "## localhub" heading line to the next heading of level 1 or 2.
fn findSection(content: []const u8) ?Range {
    const start = if (std.mem.startsWith(u8, content, section_marker))
        0
    else
        (std.mem.find(u8, content, "\n" ++ section_marker) orelse return null) + 1;

    var pos = start + section_marker.len;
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

test sectionIsOld {
    const mine = "## localhub ワークフロー\n\nmy own words\n";
    try std.testing.expect(!sectionIsOld(mine, ""));
    const record = try std.fmt.allocPrint(std.testing.allocator, "{s} {s}\n", .{ &sectionHash(mine), section_key });
    defer std.testing.allocator.free(record);
    try std.testing.expect(sectionIsOld(mine, record));
    try std.testing.expect(!sectionIsOld("## localhub\nold\n", record));
}

// ---- settings.local.json ----

fn removeScriptHooks(arena: Allocator, io: Io, left: *Left, dry_run: bool) !void {
    const existing = try files.readOptional(io, arena, settings_path, 1 << 20) orelse return;
    if (files.exists(io, settings_path ++ claude.new_suffix)) try left.append(arena, settings_path ++ claude.new_suffix);
    var root = std.json.parseFromSliceLeaky(std.json.Value, arena, existing, .{}) catch std.json.Value{ .null = {} };
    if (root != .object) {
        if (std.mem.find(u8, existing, hooks_dir) != null) {
            try report(io, "keep", settings_path, "could not parse; remove the hooks that run " ++ hooks_dir ++ "/ by hand");
        }
        return left.append(arena, settings_path);
    }
    if (!try claude.removeSettings(arena, &root, &script_hook_commands, false)) return left.append(arena, settings_path);
    if (root.object.count() == 0) {
        try report(io, "remove", settings_path, "only the hooks that ran " ++ hooks_dir ++ "/ were in it");
        if (!dry_run) try Io.Dir.cwd().deleteFile(io, settings_path);
        return;
    }
    try report(io, "edit", settings_path, "hooks that ran " ++ hooks_dir ++ "/ removed; other settings kept");
    if (!dry_run) try files.writeAtomic(io, settings_path, try claude.formatSettings(arena, root));
    try left.append(arena, settings_path);
}

// ---- Worktrees ----

/// Moves the worktrees in .lh-worktrees/ to .localhub/worktrees/, except those
/// that a run uses; the next `lh update` moves them.
fn moveWorktrees(gpa: Allocator, arena: Allocator, io: Io, left: *Left, dry_run: bool) !void {
    if (!files.exists(io, old_worktrees_dir)) return;
    const root = try std.process.currentPathAlloc(io, arena);
    const old_prefix = try std.fs.path.join(arena, &.{ root, old_worktrees_dir, "" });
    const busy = try busyWorktrees(gpa, arena, io);
    const list = try git.runOrFail(arena, io, &.{ "worktree", "list", "--porcelain" });

    var is_left = false;
    var lines = std.mem.splitScalar(u8, list, '\n');
    while (lines.next()) |line| {
        const path = if (std.mem.startsWith(u8, line, "worktree ")) line["worktree ".len..] else continue;
        if (!std.mem.startsWith(u8, path, old_prefix)) continue;
        const name = path[old_prefix.len..];
        const shown = try std.fs.path.join(arena, &.{ old_worktrees_dir, name });
        if (contains(busy, path)) {
            try report(io, "keep", shown, "a run uses it; the next lh update moves it");
            is_left = true;
            continue;
        }
        const target = try std.fs.path.join(arena, &.{ paths.worktrees_dir, name });
        if (files.exists(io, target)) {
            try report(io, "keep", shown, try std.fmt.allocPrint(arena, "{s} is there already", .{target}));
            is_left = true;
            continue;
        }
        try report(io, "move", shown, try std.fmt.allocPrint(arena, "to {s}", .{target}));
        if (dry_run) continue;
        try Io.Dir.cwd().createDirPath(io, paths.worktrees_dir);
        const result = try git.run(arena, io, &.{ "worktree", "move", path, try std.fs.path.join(arena, &.{ root, target }) });
        if (!result.success()) {
            try report(io, "keep", shown, std.mem.trim(u8, result.stderr, " \r\n"));
            is_left = true;
        }
    }
    if (is_left or dry_run) try left.append(arena, old_worktrees_dir);
}

/// The worktrees of the runs that wait or run.
fn busyWorktrees(gpa: Allocator, arena: Allocator, io: Io) ![]const []const u8 {
    if (!files.exists(io, db_mod.db_path)) return &.{};
    var db: db_mod.Db = try .open(gpa, db_mod.db_path);
    defer db.close();
    const jobs = try db_mod.jobs.listActive(&db, arena);
    const worktrees = try arena.alloc([]const u8, jobs.len);
    for (jobs, worktrees) |job, *worktree| worktree.* = job.worktree;
    return worktrees;
}

fn contains(list: []const []const u8, item: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, item)) return true;
    }
    return false;
}

// ---- .git/info/exclude ----

fn cleanExclude(arena: Allocator, io: Io, left: []const []const u8, dry_run: bool) !void {
    const exclude = try Exclude.read(arena, io);
    var removable: std.ArrayList([]const u8) = .empty;
    var is_kept = false;
    for (exclude_lines) |line| {
        if (exclude.countMissing(&.{line.pattern}) == 1) continue;
        const still_needed = for (line.covers) |path| {
            if (contains(left, path)) break true;
        } else false;
        if (still_needed) is_kept = true else try removable.append(arena, line.pattern);
    }
    if (removable.items.len > 0) {
        try report(io, "edit", exclude.path, "lines lh added removed");
        if (!dry_run) try files.writeAtomic(io, exclude.path, try exclude.without(arena, removable.items));
    }
    if (is_kept) try report(io, "keep", exclude.path, "lines lh added for files that are still there");
}

/// Lists files older versions left that lh no longer uses; the user decides whether to delete them.
fn reportUnused(arena: Allocator, io: Io) !void {
    var found: std.ArrayList(u8) = .empty;
    for (unused_files) |path| {
        if (files.exists(io, path)) try found.print(arena, "    {s}\n", .{path});
    }
    if (try files.readOptional(io, arena, "CLAUDE.md", 1 << 20)) |content| {
        if (std.mem.find(u8, content, section_marker) != null) {
            try found.appendSlice(arena, "    CLAUDE.md (" ++ section_marker ++ " section)\n");
        }
    }
    if (found.items.len == 0) return;
    try cli.write(io, "\nLeft by an older version of lh and no longer used (safe to remove):\n");
    try cli.write(io, found.items);
}
