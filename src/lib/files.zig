const std = @import("std");
const Io = std.Io;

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
