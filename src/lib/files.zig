const std = @import("std");
const paths = @import("paths.zig");
const Io = std.Io;

/// Contents of attached files, named by their SHA-256.
const attached_dir = paths.localhub_dir ++ "/files";

pub const max_attached_size = 100 << 20;

pub fn attachedPath(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fs.path.join(arena, &.{ attached_dir, name });
}

pub fn deleteAttached(arena: std.mem.Allocator, io: Io, name: []const u8) !void {
    Io.Dir.cwd().deleteFile(io, try attachedPath(arena, name)) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

pub fn sha256(content: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(content, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

/// Keeps the content of an attached file and returns its SHA-256.
pub fn store(arena: std.mem.Allocator, io: Io, content: []const u8) ![64]u8 {
    const name = sha256(content);
    const path = try attachedPath(arena, &name);
    if (!exists(io, path)) {
        try Io.Dir.cwd().createDirPath(io, attached_dir);
        try writeAtomic(io, path, content);
    }
    return name;
}

/// Append bytes to an existing file.
pub fn append(io: Io, sub_path: []const u8, bytes: []const u8) !void {
    const file = try Io.Dir.cwd().openFile(io, sub_path, .{ .mode = .write_only });
    defer file.close(io);
    try file.writePositionalAll(io, bytes, try file.length(io));
}

/// Append bytes to a file, creating it if missing.
pub fn appendOrCreate(io: Io, sub_path: []const u8, bytes: []const u8) !void {
    const file = try Io.Dir.cwd().createFile(io, sub_path, .{ .truncate = false });
    defer file.close(io);
    try file.writePositionalAll(io, bytes, try file.length(io));
}

/// Replace a file's content so readers never see a partial write.
pub fn writeAtomic(io: Io, sub_path: []const u8, bytes: []const u8) !void {
    var af = try Io.Dir.cwd().createFileAtomic(io, sub_path, .{ .replace = true });
    defer af.deinit(io);
    try af.file.writeStreamingAll(io, bytes);
    try af.replace(io);
}

/// Read a whole file. Returns null if it does not exist.
pub fn readOptional(io: Io, gpa: std.mem.Allocator, sub_path: []const u8, limit: usize) !?[]u8 {
    return Io.Dir.cwd().readFileAlloc(io, sub_path, gpa, .limited(limit)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => err,
    };
}

/// Whether a path exists (symlinks are not followed).
pub fn exists(io: Io, sub_path: []const u8) bool {
    Io.Dir.cwd().access(io, sub_path, .{ .follow_symlinks = false }) catch return false;
    return true;
}
