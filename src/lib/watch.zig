//! Waits for changes of files and folders: kqueue on macOS, inotify on Linux. A
//! folder is watched for its entries; on Linux also for writes to its files.

const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;
const c = std.c;
const linux = std.os.linux;
const posix = std.posix;

pub const is_supported = switch (builtin.os.tag) {
    .macos, .linux => true,
    else => false,
};

pub const Error = error{
    /// Not macOS or Linux.
    Unsupported,
    NotFound,
    /// Not readable, or another problem.
    CannotWatch,
    /// The limit of open files or of watches.
    TooManyWatches,
} || Allocator.Error;

pub const Watcher = struct {
    gpa: Allocator,
    /// The kqueue or the inotify instance.
    fd: posix.fd_t,
    /// On macOS, the files open for kqueue; on Linux, nothing to close one by one.
    files: std.ArrayList(posix.fd_t) = .empty,
    count: usize = 0,
    /// Leaves files for the rest of the process on macOS, where each watch is one.
    max_count: usize,

    pub fn init(gpa: Allocator) Error!Watcher {
        if (!is_supported) return error.Unsupported;
        const limit = posix.getrlimit(.NOFILE) catch return error.Unsupported;
        return .{ .gpa = gpa, .fd = try open(), .max_count = @intCast(@min(limit.cur / 2, 4096)) };
    }

    pub fn deinit(watcher: *Watcher) void {
        watcher.closeFiles();
        closeFd(watcher.fd);
        watcher.files.deinit(watcher.gpa);
    }

    /// Stops watching everything, with no event for it.
    pub fn clear(watcher: *Watcher) Error!void {
        watcher.closeFiles();
        closeFd(watcher.fd);
        watcher.fd = try open();
    }

    pub fn add(watcher: *Watcher, path: []const u8) Error!void {
        if (watcher.count >= watcher.max_count) return error.TooManyWatches;
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (path.len >= buffer.len) return error.CannotWatch;
        @memcpy(buffer[0..path.len], path);
        buffer[path.len] = 0;
        const path_z: [*:0]const u8 = buffer[0..path.len :0];
        switch (builtin.os.tag) {
            .macos => {
                const file = c.open(path_z, .{ .EVTONLY = true, .CLOEXEC = true });
                if (file < 0) return switch (posix.errno(file)) {
                    .NOENT, .NOTDIR => error.NotFound,
                    .MFILE, .NFILE => error.TooManyWatches,
                    else => error.CannotWatch,
                };
                errdefer _ = c.close(file);
                try watcher.files.append(watcher.gpa, file);
                var change: c.Kevent = .{
                    .ident = @intCast(file),
                    .filter = c.EVFILT.VNODE,
                    .flags = c.EV.ADD | c.EV.CLEAR,
                    .fflags = c.NOTE.WRITE | c.NOTE.EXTEND | c.NOTE.DELETE | c.NOTE.RENAME | c.NOTE.REVOKE,
                    .data = 0,
                    .udata = 0,
                };
                if (c.kevent(watcher.fd, @ptrCast(&change), 1, @ptrCast(&change), 0, null) < 0) {
                    _ = watcher.files.pop();
                    return error.CannotWatch;
                }
            },
            .linux => {
                const mask = linux.IN.MODIFY | linux.IN.CLOSE_WRITE | linux.IN.CREATE | linux.IN.DELETE | linux.IN.MOVE |
                    linux.IN.DELETE_SELF | linux.IN.MOVE_SELF;
                const rc = linux.inotify_add_watch(watcher.fd, path_z, mask);
                switch (linux.errno(rc)) {
                    .SUCCESS => {},
                    .NOENT, .NOTDIR => return error.NotFound,
                    .NOSPC => return error.TooManyWatches,
                    else => return error.CannotWatch,
                }
            },
            else => return error.Unsupported,
        }
        watcher.count += 1;
    }

    /// Waits up to `timeout_ms` for a change, and takes all the changes that came.
    /// True if there was one.
    pub fn wait(watcher: *Watcher, timeout_ms: u32) bool {
        switch (builtin.os.tag) {
            .macos => {
                var events: [64]c.Kevent = undefined;
                const timeout: c.timespec = .{ .sec = @intCast(timeout_ms / 1000), .nsec = @intCast(timeout_ms % 1000 * std.time.ns_per_ms) };
                const n = c.kevent(watcher.fd, &events, 0, &events, events.len, &timeout);
                if (n <= 0) return false;
                const none: c.timespec = .{ .sec = 0, .nsec = 0 };
                while (c.kevent(watcher.fd, &events, 0, &events, events.len, &none) > 0) {}
                return true;
            },
            .linux => {
                var fds = [_]posix.pollfd{.{ .fd = watcher.fd, .events = posix.POLL.IN, .revents = 0 }};
                const n = posix.poll(&fds, @intCast(timeout_ms)) catch return false;
                if (n == 0) return false;
                var buffer: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
                while (linux.errno(linux.read(watcher.fd, &buffer, buffer.len)) == .SUCCESS) {}
                return true;
            },
            else => return false,
        }
    }

    fn closeFiles(watcher: *Watcher) void {
        for (watcher.files.items) |file| closeFd(file);
        watcher.files.clearRetainingCapacity();
        watcher.count = 0;
    }
};

fn open() Error!posix.fd_t {
    switch (builtin.os.tag) {
        .macos => {
            const fd = c.kqueue();
            return if (fd < 0) error.TooManyWatches else fd;
        },
        .linux => {
            const rc = linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC);
            if (linux.errno(rc) != .SUCCESS) return error.TooManyWatches;
            return @intCast(rc);
        },
        else => return error.Unsupported,
    }
}

fn closeFd(fd: posix.fd_t) void {
    switch (builtin.os.tag) {
        .macos => _ = c.close(fd),
        .linux => _ = linux.close(fd),
        else => {},
    }
}

const testing = std.testing;

test "a write, a new file and a rename wake it, and nothing else does" {
    if (!is_supported) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "a" });
    const file = try std.fs.path.join(testing.allocator, &.{ dir, "file" });
    defer testing.allocator.free(file);

    var watcher: Watcher = try .init(testing.allocator);
    defer watcher.deinit();
    try testing.expectError(error.NotFound, watcher.add("no/such/path"));
    try watcher.add(dir);
    try watcher.add(file);
    try testing.expect(!watcher.wait(50));

    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "b" });
    try testing.expect(watcher.wait(1000));
    try testing.expect(!watcher.wait(50));

    try tmp.dir.writeFile(io, .{ .sub_path = "new", .data = "c" });
    try testing.expect(watcher.wait(1000));
    try tmp.dir.rename("new", tmp.dir, "file", io);
    try testing.expect(watcher.wait(1000));

    try watcher.clear();
    try tmp.dir.writeFile(io, .{ .sub_path = "other", .data = "d" });
    try testing.expect(!watcher.wait(50));
}
