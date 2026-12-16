//! The conflicts of merging the base branch into the branch of a proposal, and
//! the tree of the merge once they are resolved. No working tree is touched.

const std = @import("std");
const App = @import("app.zig").App;
const branches = @import("branches.zig");
const diff = @import("diff.zig");
const files_mod = @import("files.zig");
const git = @import("git.zig");
const GitCache = @import("git_cache.zig").GitCache;
const paths = @import("paths.zig");

const Allocator = std.mem.Allocator;

const content_path = paths.localhub_dir ++ "/tmp/conflict-content";
const index_path = paths.localhub_dir ++ "/tmp/conflict-index";
/// Long, so that no line of a file looks like a conflict marker.
const marker_size = 97;

pub const Side = enum { branch, base };

pub const Conflict = struct {
    /// Its first line in the file of the branch.
    line: u32,
    branch: []const u8,
    base: []const u8,
    /// The text before both changes.
    origin: []const u8,
};

pub const Segment = union(enum) {
    merged: struct { text: []const u8 },
    conflict: Conflict,
};

const Blob = struct { mode: []const u8, hash: []const u8 };

pub const File = struct {
    path: []const u8,
    kind: enum { text, deletion, binary, unsupported },
    /// The whole file in order; only for `text`.
    segments: []const Segment = &.{},
    /// The side without the file; only for `deletion`.
    deleted_by: ?Side = null,
    branch: ?Blob = null,
    base: ?Blob = null,
};

pub const Conflicts = struct {
    /// Has all that git could merge.
    tree: []const u8,
    files: []const File,
};

// ---- Find ----

pub fn find(app: *App, cache: *GitCache, base: []const u8, head: []const u8) !Conflicts {
    const result = try cache.run(app.arena, app.io, &.{ "merge-tree", "--write-tree", "--no-messages", "-z", base, head });
    if (result.exit_code > 1) return error.GitCommandFailed;
    var records = std.mem.tokenizeScalar(u8, result.stdout, 0);
    const tree = std.mem.trim(u8, records.next() orelse return error.GitCommandFailed, " \r\n");

    var stages: std.StringArrayHashMapUnmanaged(Stages) = .empty;
    while (records.next()) |record| try addStage(app.arena, &stages, record);
    const found = try app.arena.alloc(File, stages.count());
    for (stages.keys(), stages.values(), found) |path, file_stages, *file| {
        file.* = describe(path, file_stages);
        if (file.kind == .text) try readText(app, cache, file, file_stages.origin);
    }
    return .{ .tree = tree, .files = found };
}

const Stages = struct { origin: ?Blob = null, base: ?Blob = null, branch: ?Blob = null };

/// Reads "<mode> <hash> <stage>\t<path>".
fn addStage(arena: Allocator, stages: *std.StringArrayHashMapUnmanaged(Stages), record: []const u8) !void {
    const tab = std.mem.findScalar(u8, record, '\t') orelse return error.GitCommandFailed;
    var fields = std.mem.splitScalar(u8, record[0..tab], ' ');
    const blob: Blob = .{ .mode = fields.first(), .hash = fields.next() orelse return error.GitCommandFailed };
    const entry = try stages.getOrPutValue(arena, record[tab + 1 ..], .{});
    const stage = fields.next() orelse return error.GitCommandFailed;
    switch (stage[0]) {
        '1' => entry.value_ptr.origin = blob,
        '2' => entry.value_ptr.base = blob,
        else => entry.value_ptr.branch = blob,
    }
}

fn describe(path: []const u8, stages: Stages) File {
    var file: File = .{ .path = path, .kind = .unsupported, .branch = stages.branch, .base = stages.base };
    for ([_]?Blob{ stages.origin, stages.base, stages.branch }) |stage| {
        // Neither a link nor a submodule.
        if (stage) |blob| if (!std.mem.startsWith(u8, blob.mode, "100")) return file;
    }
    if (stages.branch != null and stages.base != null) {
        file.kind = .text;
    } else if (stages.origin != null and (stages.branch != null or stages.base != null)) {
        file.kind = .deletion;
        file.deleted_by = if (stages.branch == null) .branch else .base;
    }
    return file;
}

/// Fills in the segments, or finds that it is not a text.
fn readText(app: *App, cache: *GitCache, file: *File, origin: ?Blob) !void {
    const branch = (file.branch orelse return).hash;
    const base = (file.base orelse return).hash;
    const result = try cache.run(app.arena, app.io, &.{
        "merge-file",                                            "-p",                                                       "--object-id",
        "--diff3",                                               std.fmt.comptimePrint("--marker-size={d}", .{marker_size}), branch,
        if (origin) |blob| blob.hash else emptyBlob(branch.len), base,
    });
    if (result.exit_code > 127) {
        file.kind = .binary;
        return;
    }
    const segments = try parseSegments(app.arena, result.stdout);
    // Another kind of conflict, such as in the mode.
    if (result.success()) {
        file.kind = .unsupported;
        return;
    }
    try setLines(app, segments, branch);
    file.segments = segments;
}

fn emptyBlob(hash_len: usize) []const u8 {
    return if (hash_len == 40)
        "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
    else
        "473a0f4c3be8a93681a267e3b1e9a7dcda1185436fe141f7749120a303721813";
}

fn parseSegments(arena: Allocator, text: []const u8) ![]Segment {
    var segments: std.ArrayList(Segment) = .empty;
    var part_start: usize = 0;
    var conflict: Conflict = undefined;
    var line_start: usize = 0;
    while (line_start < text.len) {
        const line_end = if (std.mem.findScalarPos(u8, text, line_start, '\n')) |end| end + 1 else text.len;
        if (markerOf(text[line_start..line_end])) |marker| {
            const part = text[part_start..line_start];
            part_start = line_end;
            switch (marker) {
                '<' => {
                    if (part.len > 0) try segments.append(arena, .{ .merged = .{ .text = part } });
                    conflict = .{ .line = 0, .branch = "", .base = "", .origin = "" };
                },
                '|' => conflict.branch = part,
                '=' => conflict.origin = part,
                else => {
                    conflict.base = part;
                    try segments.append(arena, .{ .conflict = conflict });
                },
            }
        }
        line_start = line_end;
    }
    if (part_start < text.len) try segments.append(arena, .{ .merged = .{ .text = text[part_start..] } });
    return segments.items;
}

fn markerOf(line: []const u8) ?u8 {
    if (line.len < marker_size or std.mem.findScalar(u8, "<|=>", line[0]) == null) return null;
    for (line[0..marker_size]) |c| if (c != line[0]) return null;
    return line[0];
}

/// The merged parts can have lines that only the base branch has, so the lines of
/// the conflicts are followed to the file of the branch.
fn setLines(app: *App, segments: []Segment, branch_blob: []const u8) !void {
    var text: std.ArrayList(u8) = .empty;
    for (segments) |*segment| switch (segment.*) {
        .merged => |merged| try text.appendSlice(app.arena, merged.text),
        .conflict => |*conflict| {
            conflict.line = branches.countLines(text.items) + 1;
            try text.appendSlice(app.arena, conflict.branch);
        },
    };
    const own = try writeBlob(app, text.items);
    if (std.mem.eql(u8, own, branch_blob)) return;
    const patch = try git.runOrFail(app.arena, app.io, &.{ "diff", "--no-ext-diff", "--no-color", "-U0", own, branch_blob });
    const changed = try diff.parse(app.arena, patch);
    if (changed.len == 0) return;
    for (segments) |*segment| switch (segment.*) {
        .merged => {},
        .conflict => |*conflict| conflict.line = branches.lineAfter(changed[0], conflict.line) orelse conflict.line,
    };
}

fn writeBlob(app: *App, content: []const u8) ![]const u8 {
    try files_mod.writeAtomic(app.io, content_path, content);
    defer std.Io.Dir.cwd().deleteFile(app.io, content_path) catch {};
    const full_path = try std.Io.Dir.cwd().realPathFileAlloc(app.io, content_path, app.arena);
    const hash = try git.runOrFail(app.arena, app.io, &.{ "hash-object", "-w", "--no-filters", full_path });
    return std.mem.trim(u8, hash, " \r\n");
}

// ---- Resolve ----

/// What to do with one file: take this content, or the file of one side, which
/// can be without it.
pub const Resolution = struct {
    path: []const u8,
    content: ?[]const u8 = null,
    side: ?Side = null,
};

/// The tree of the merge with these resolutions, which must cover all files.
pub fn resolve(app: *App, conflicts: Conflicts, resolutions: []const Resolution) ![]const u8 {
    const db = &app.db;
    for (resolutions) |resolution| {
        if (fileOf(conflicts, resolution.path) == null) {
            return db.refuse(error.InvalidRequest, "{s} has no conflict", .{resolution.path});
        }
    }
    const root = try std.process.currentPathAlloc(app.io, app.arena);
    const index = try std.fs.path.join(app.arena, &.{ root, index_path });
    defer std.Io.Dir.cwd().deleteFile(app.io, index_path) catch {};
    _ = try runIndex(app, index, &.{ "read-tree", conflicts.tree });
    for (conflicts.files) |file| {
        if (file.kind == .unsupported) {
            return db.refuse(error.MergeConflict, "{s} can only be resolved with git", .{file.path});
        }
        const resolution = for (resolutions) |resolution| {
            if (std.mem.eql(u8, resolution.path, file.path)) break resolution;
        } else return db.refuse(error.MergeConflict, "{s} is not resolved", .{file.path});
        if (try resolvedBlob(app, file, resolution)) |blob| {
            const entry = try std.fmt.allocPrint(app.arena, "{s},{s},{s}", .{ blob.mode, blob.hash, file.path });
            _ = try runIndex(app, index, &.{ "update-index", "--add", "--cacheinfo", entry });
        } else {
            _ = try runIndex(app, index, &.{ "update-index", "--force-remove", "--", file.path });
        }
    }
    return std.mem.trim(u8, try runIndex(app, index, &.{"write-tree"}), " \r\n");
}

fn fileOf(conflicts: Conflicts, path: []const u8) ?File {
    for (conflicts.files) |file| if (std.mem.eql(u8, file.path, path)) return file;
    return null;
}

/// Null: the file is deleted.
fn resolvedBlob(app: *App, file: File, resolution: Resolution) !?Blob {
    if (resolution.content) |content| {
        if (file.kind != .text) return app.db.refuse(error.InvalidRequest, "choose one side for {s}", .{file.path});
        return .{ .mode = (file.branch orelse return error.UnexpectedValue).mode, .hash = try writeBlob(app, content) };
    }
    const side = resolution.side orelse return app.db.refuse(error.InvalidRequest, "{s} has neither content nor side", .{file.path});
    return if (side == .branch) file.branch else file.base;
}

fn runIndex(app: *App, index: []const u8, args: []const []const u8) ![]const u8 {
    const result = try git.runWithIndex(app.arena, app.io, index, args);
    return if (result.success()) result.stdout else error.GitCommandFailed;
}

const testing = std.testing;

test parseSegments {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const open: [marker_size]u8 = @splat('<');
    const middle: [marker_size]u8 = @splat('|');
    const equal: [marker_size]u8 = @splat('=');
    const close: [marker_size]u8 = @splat('>');
    const text = "a\n=======\n" ++ open ++ " x\nB1\n" ++ middle ++ " x\n" ++ equal ++ "\nB2\nB3\n" ++ close ++ " x\nc";
    const segments = try parseSegments(arena.allocator(), text);
    const expected = [_]Segment{
        .{ .merged = .{ .text = "a\n=======\n" } },
        .{ .conflict = .{ .line = 0, .branch = "B1\n", .origin = "", .base = "B2\nB3\n" } },
        .{ .merged = .{ .text = "c" } },
    };
    try testing.expectEqualDeep(@as([]const Segment, &expected), segments);
}

test describe {
    const blob: Blob = .{ .mode = "100644", .hash = "a" };
    const link: Blob = .{ .mode = "120000", .hash = "b" };
    try testing.expectEqual(.text, describe("f", .{ .base = blob, .branch = blob }).kind);
    try testing.expectEqual(.branch, describe("f", .{ .origin = blob, .base = blob }).deleted_by);
    try testing.expectEqual(.base, describe("f", .{ .origin = blob, .branch = blob }).deleted_by);
    // A file that each side gave another name.
    try testing.expectEqual(.unsupported, describe("f", .{ .branch = blob }).kind);
    try testing.expectEqual(.unsupported, describe("f", .{ .origin = blob, .base = link, .branch = blob }).kind);
}
