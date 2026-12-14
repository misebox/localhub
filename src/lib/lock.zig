const std = @import("std");
const Io = std.Io;

pub const Lock = struct {
    file: Io.File,
    io: Io,

    /// Acquire an exclusive file lock.
    pub fn acquire(io: Io, lock_path: []const u8) !Lock {
        if (std.fs.path.dirname(lock_path)) |dir| {
            try Io.Dir.cwd().createDirPath(io, dir);
        }

        const file = try Io.Dir.cwd().createFile(io, lock_path, .{
            .truncate = false,
            .lock = .exclusive,
        });

        return .{ .file = file, .io = io };
    }

    /// Release the lock.
    pub fn release(self: *Lock) void {
        self.file.unlock(self.io);
        self.file.close(self.io);
    }
};
