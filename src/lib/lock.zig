const std = @import("std");

pub const Lock = struct {
    file: std.fs.File,

    /// Acquire an exclusive file lock.
    pub fn acquire(lock_path: []const u8) !Lock {
        // Ensure parent directory exists
        if (std.fs.path.dirname(lock_path)) |dir| {
            std.fs.cwd().makePath(dir) catch {};
        }

        const file = try std.fs.cwd().createFile(lock_path, .{
            .truncate = false,
        });

        file.lock(.exclusive) catch |err| {
            file.close();
            return err;
        };

        return .{ .file = file };
    }

    /// Release the lock.
    pub fn release(self: *Lock) void {
        self.file.unlock();
        self.file.close();
    }
};
