//! The scratch files of a project: plain files and folders in .localhub/scratch/,
//! which are not committed. Paths are relative to that folder; "" is the folder.

const std = @import("std");
const date = @import("date.zig");
const files = @import("files.zig");
const lock_mod = @import("lock.zig");
const paths = @import("paths.zig");
const text_file = @import("text_file.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const dir = paths.localhub_dir ++ "/scratch";
/// The most a file can have to be written or read whole.
pub const max_size = 16 << 20;
/// Larger files are not searched.
pub const max_search_size = 1 << 20;
/// A file with a NUL byte in this many first bytes is not text.
const binary_check_size = 8000;
const lock_path = paths.localhub_dir ++ "/tmp/scratch.lock";

/// A checked path: `path` as the user means it, `full` from the project's root.
pub const Place = struct {
    path: []const u8,
    full: []const u8,

    pub fn isTop(place: Place) bool {
        return place.path.len == 0;
    }
};

/// `path` without a slash at its end, if it is relative and has no empty, "." or
/// ".." part and no NUL.
pub fn clean(path: []const u8) error{InvalidPath}![]const u8 {
    if (path.len == 0) return "";
    const trimmed = if (path[path.len - 1] == '/') path[0 .. path.len - 1] else path;
    if (trimmed.len == 0 or trimmed[0] == '/' or std.mem.findScalar(u8, trimmed, 0) != null) return error.InvalidPath;
    var parts = std.mem.splitScalar(u8, trimmed, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return error.InvalidPath;
    }
    return trimmed;
}

/// Checks `path`, and that no symlink on the way to it leads outside the folder.
pub fn resolve(arena: Allocator, io: Io, path: []const u8) !Place {
    return resolveIn(arena, io, dir, path);
}

/// `resolve` in the folder `folder`.
fn resolveIn(arena: Allocator, io: Io, folder: []const u8, path: []const u8) !Place {
    const relative = try clean(path);
    const place: Place = .{ .path = relative, .full = if (relative.len == 0) folder else try std.fs.path.join(arena, &.{ folder, relative }) };
    const top = realPath(arena, io, folder) catch |err| switch (err) {
        // Nothing is in it yet.
        error.FileNotFound => return place,
        else => return err,
    };
    // The nearest part of the path that exists: what is missing is made inside it.
    var at = place.full;
    while (true) {
        const real = realPath(arena, io, at) catch |err| switch (err) {
            error.FileNotFound => {
                at = std.fs.path.dirname(at) orelse return place;
                continue;
            },
            else => return err,
        };
        if (!isInside(real, top)) return error.OutsideScratch;
        return place;
    }
}

fn realPath(arena: Allocator, io: Io, path: []const u8) ![]const u8 {
    return Io.Dir.cwd().realPathFileAlloc(io, path, arena);
}

fn isInside(path: []const u8, top: []const u8) bool {
    if (!std.mem.startsWith(u8, path, top)) return false;
    return path.len == top.len or path[top.len] == '/';
}

pub const Kind = enum { directory, file };

pub const Entry = struct {
    name: []const u8,
    kind: Kind,
    /// 0 for a folder.
    size: u64,
    /// "2026-01-31T09:15:00Z"
    modified_at: []const u8,

    fn isBefore(_: void, a: Entry, b: Entry) bool {
        if (a.kind != b.kind) return a.kind == .directory;
        return std.ascii.lessThanIgnoreCase(a.name, b.name);
    }
};

/// The folders and then the files in a folder, each by name. Symlinks are listed
/// as what they lead to.
pub fn list(arena: Allocator, io: Io, place: Place) ![]const Entry {
    var folder = try Io.Dir.cwd().openDir(io, place.full, .{ .iterate = true });
    defer folder.close(io);
    var entries: std.ArrayList(Entry) = .empty;
    var it = folder.iterate();
    while (try it.next(io)) |found| {
        const stat = folder.statFile(io, found.name, .{}) catch continue;
        const kind: Kind = switch (stat.kind) {
            .directory => .directory,
            .file => .file,
            else => continue,
        };
        try entries.append(arena, .{
            .name = try arena.dupe(u8, found.name),
            .kind = kind,
            .size = if (kind == .file) stat.size else 0,
            .modified_at = try timeOf(arena, stat),
        });
    }
    std.mem.sort(Entry, entries.items, {}, Entry.isBefore);
    return entries.items;
}

pub fn timeOf(arena: Allocator, stat: Io.File.Stat) ![]const u8 {
    return arena.dupe(u8, &date.utc(stat.mtime.toSeconds()));
}

/// The whole file. error.IsDir for a folder.
pub fn read(arena: Allocator, io: Io, place: Place) ![]const u8 {
    return Io.Dir.cwd().readFileAlloc(io, place.full, arena, .limited(max_size + 1)) catch |err| switch (err) {
        error.StreamTooLong => error.FileTooBig,
        else => err,
    };
}

/// Without NUL in its start, and UTF-8.
pub fn isText(bytes: []const u8) bool {
    if (std.mem.findScalar(u8, bytes[0..@min(bytes.len, binary_check_size)], 0) != null) return false;
    return std.unicode.utf8ValidateSlice(bytes);
}

/// A new file, with the folders on the way. error.PathAlreadyExists if there is one.
pub fn create(io: Io, place: Place, bytes: []const u8) !void {
    if (place.isTop()) return error.IsDir;
    if (bytes.len > max_size) return error.FileTooBig;
    if (std.fs.path.dirname(place.full)) |parent| try Io.Dir.cwd().createDirPath(io, parent);
    var atomic = try Io.Dir.cwd().createFileAtomic(io, place.full, .{});
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, bytes);
    try atomic.link(io);
}

/// Replaces a file. error.EditConflict if it is no longer the one with the revision `seen`.
pub fn replace(arena: Allocator, io: Io, place: Place, bytes: []const u8, seen: ?[]const u8) !void {
    if (place.isTop()) return error.IsDir;
    if (bytes.len > max_size) return error.FileTooBig;
    var lock: lock_mod.Lock = try .acquire(io, lock_path);
    defer lock.release();
    const stat = try Io.Dir.cwd().statFile(io, place.full, .{});
    if (stat.kind != .file) return error.IsDir;
    if (seen) |revision| {
        if (!std.mem.eql(u8, revision, &text_file.revisionOf(try read(arena, io, place)))) return error.EditConflict;
    }
    try files.writeAtomic(io, place.full, bytes);
}

/// A new folder, with the folders on the way. error.PathAlreadyExists if there is one.
pub fn makeFolder(io: Io, place: Place) !void {
    if (place.isTop() or files.exists(io, place.full)) return error.PathAlreadyExists;
    try Io.Dir.cwd().createDirPath(io, place.full);
}

/// Moves a file or a folder, but over nothing. Makes the folders on the way.
pub fn move(io: Io, from: Place, to: Place) !void {
    if (from.isTop() or to.isTop()) return error.TopFolder;
    if (!files.exists(io, from.full)) return error.FileNotFound;
    if (isInside(to.path, from.path)) return error.IntoItself;
    if (std.fs.path.dirname(to.full)) |parent| try Io.Dir.cwd().createDirPath(io, parent);
    try Io.Dir.cwd().renamePreserve(from.full, Io.Dir.cwd(), to.full, io);
}

/// Deletes a file, or a folder: an empty one unless `is_recursive`. A symlink
/// goes, not what it leads to.
pub fn delete(io: Io, place: Place, is_recursive: bool) !void {
    if (place.isTop()) return error.TopFolder;
    const cwd = Io.Dir.cwd();
    const stat = try cwd.statFile(io, place.full, .{ .follow_symlinks = false });
    if (stat.kind != .directory) return cwd.deleteFile(io, place.full);
    if (is_recursive) return cwd.deleteTree(io, place.full);
    try cwd.deleteDir(io, place.full);
}

/// A name that has the text (no `line`), or a line of a file.
pub const Hit = struct {
    path: []const u8,
    line: ?u32 = null,
    text: ?[]const u8 = null,

    fn isBefore(_: void, a: Hit, b: Hit) bool {
        const order = std.mem.order(u8, a.path, b.path);
        if (order != .eq) return order == .lt;
        return (a.line orelse 0) < (b.line orelse 0);
    }
};

/// The names and the lines of text files that have `text`, in any case. Files over
/// `max_search_size`, other files and symlinks are skipped.
pub fn search(arena: Allocator, io: Io, text: []const u8) ![]const Hit {
    return searchIn(arena, io, dir, text);
}

/// `search` in the folder `folder`.
fn searchIn(arena: Allocator, io: Io, folder: []const u8, text: []const u8) ![]const Hit {
    var hits: std.ArrayList(Hit) = .empty;
    var top = Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return hits.items,
        else => return err,
    };
    defer top.close(io);
    var walker = try top.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .directory and entry.kind != .file) continue;
        const path = try arena.dupe(u8, entry.path);
        if (std.ascii.findIgnoreCase(entry.basename, text) != null) try hits.append(arena, .{ .path = path });
        if (entry.kind != .file) continue;
        const stat = entry.dir.statFile(io, entry.basename, .{ .follow_symlinks = false }) catch continue;
        if (stat.size > max_search_size) continue;
        const bytes = entry.dir.readFileAlloc(io, entry.basename, arena, .limited(max_search_size + 1)) catch continue;
        if (!isText(bytes)) continue;
        try findLines(arena, &hits, path, bytes, text);
    }
    std.mem.sort(Hit, hits.items, {}, Hit.isBefore);
    return hits.items;
}

fn findLines(arena: Allocator, hits: *std.ArrayList(Hit), path: []const u8, bytes: []const u8, text: []const u8) !void {
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    var number: u32 = 0;
    while (lines.next()) |line| {
        number += 1;
        if (std.ascii.findIgnoreCase(line, text) == null) continue;
        try hits.append(arena, .{ .path = path, .line = number, .text = std.mem.trim(u8, line, " \t\r") });
    }
}

const testing = std.testing;

test clean {
    try testing.expectEqualStrings("", try clean(""));
    try testing.expectEqualStrings("notes/a.md", try clean("notes/a.md"));
    try testing.expectEqualStrings("notes", try clean("notes/"));
    try testing.expectEqualStrings("..a/b..", try clean("..a/b.."));
    for ([_][]const u8{ "/", "/etc/passwd", "..", "../a", "a/../b", "a/..", ".", "./a", "a//b", "a/./b", "//", "a\x00b" }) |path| {
        try testing.expectError(error.InvalidPath, clean(path));
    }
}

test isInside {
    try testing.expect(isInside("/p/.localhub/scratch", "/p/.localhub/scratch"));
    try testing.expect(isInside("/p/.localhub/scratch/a", "/p/.localhub/scratch"));
    try testing.expect(!isInside("/p/.localhub/scratch2", "/p/.localhub/scratch"));
    try testing.expect(!isInside("/p/.localhub", "/p/.localhub/scratch"));
}

test isText {
    try testing.expect(isText("# Notes\n"));
    try testing.expect(isText(""));
    try testing.expect(!isText("PNG\x00\x01"));
    try testing.expect(!isText("\xff\xfe"));
}

test findLines {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var hits: std.ArrayList(Hit) = .empty;
    try findLines(arena.allocator(), &hits, "a.md", "one\n  Two words\nthree\ntwo\n", "TWO");
    try testing.expectEqual(2, hits.items.len);
    try testing.expectEqual(2, hits.items[0].line);
    try testing.expectEqualStrings("Two words", hits.items[0].text.?);
    try testing.expectEqual(4, hits.items[1].line);
}

test "resolveIn refuses symlinks that lead outside, and list and search read the folder" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "scratch/notes");
    try tmp.dir.writeFile(io, .{ .sub_path = "scratch/notes/Plan.md", .data = "# Plan\nship the plan\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "scratch/image.png", .data = "PNG\x00plan" });
    try tmp.dir.writeFile(io, .{ .sub_path = "secret", .data = "plan" });
    try tmp.dir.symLink(io, "..", "scratch/out", .{ .is_directory = true });
    try tmp.dir.symLink(io, "notes", "scratch/inside", .{ .is_directory = true });
    const folder = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/scratch", .{tmp.sub_path});

    try testing.expectEqualStrings("notes/new/a.md", (try resolveIn(arena, io, folder, "notes/new/a.md")).path);
    try testing.expectEqualStrings("inside/Plan.md", (try resolveIn(arena, io, folder, "inside/Plan.md")).path);
    for ([_][]const u8{ "out", "out/secret", "out/new/a.md" }) |path| {
        try testing.expectError(error.OutsideScratch, resolveIn(arena, io, folder, path));
    }
    try testing.expectError(error.InvalidPath, resolveIn(arena, io, folder, "../secret"));

    const entries = try list(arena, io, try resolveIn(arena, io, folder, ""));
    try testing.expectEqual(4, entries.len);
    try testing.expectEqual(Kind.directory, entries[0].kind);
    try testing.expectEqualStrings("image.png", entries[3].name);
    try testing.expectEqual(8, entries[3].size);

    // Not in the image, nor through the symlinks.
    const hits = try searchIn(arena, io, folder, "PLAN");
    try testing.expectEqual(3, hits.len);
    try testing.expectEqualStrings("notes/Plan.md", hits[0].path);
    try testing.expectEqual(null, hits[0].line);
    try testing.expectEqual(1, hits[1].line);
    try testing.expectEqualStrings("ship the plan", hits[2].text.?);
}

test "Hit.isBefore puts the name first, then the lines in order" {
    var hits = [_]Hit{ .{ .path = "b", .line = 3 }, .{ .path = "a", .line = 2 }, .{ .path = "b" }, .{ .path = "b", .line = 1 } };
    std.mem.sort(Hit, &hits, {}, Hit.isBefore);
    try testing.expectEqualStrings("a", hits[0].path);
    try testing.expectEqual(null, hits[1].line);
    try testing.expectEqual(1, hits[2].line);
    try testing.expectEqual(3, hits[3].line);
}
