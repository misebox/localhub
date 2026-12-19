//! Places to run a command in, shared by all projects: a run holds a lock on one
//! of the files `<state>/run-slots/<i>.lock`, `i` below the limit. The system
//! drops the lock when the process ends, however it ends.

const std = @import("std");
const Io = std.Io;

const Allocator = std.mem.Allocator;

pub const Slot = struct {
    file: Io.File,

    pub fn release(slot: Slot, io: Io) void {
        slot.file.unlock(io);
        slot.file.close(io);
    }
};

/// A free slot below `limit`, or null if each is held.
pub fn take(arena: Allocator, io: Io, state_dir: []const u8, limit: u16) !?Slot {
    const dir = try std.fs.path.join(arena, &.{ state_dir, "run-slots" });
    try Io.Dir.cwd().createDirPath(io, dir);
    for (0..limit) |i| {
        const path = try std.fmt.allocPrint(arena, "{s}/{d}.lock", .{ dir, i });
        const file = Io.Dir.cwd().createFile(io, path, .{
            .truncate = false,
            .lock = .exclusive,
            .lock_nonblocking = true,
        }) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
        return .{ .file = file };
    }
    return null;
}

test take {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const state = try tmp.dir.realPathFileAlloc(io, ".", arena);

    const first = try take(arena, io, state, 2) orelse return error.TestUnexpectedResult;
    const second = try take(arena, io, state, 2) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(null, try take(arena, io, state, 2));
    second.release(io);
    const again = try take(arena, io, state, 2) orelse return error.TestUnexpectedResult;
    again.release(io);
    first.release(io);
}
