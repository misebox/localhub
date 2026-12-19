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
    /// On Linux, the tag of each watch.
    tags: std.AutoHashMapUnmanaged(i32, u32) = .empty,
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
        watcher.tags.deinit(watcher.gpa);
    }

    /// Stops watching everything, with no event for it.
    pub fn clear(watcher: *Watcher) Error!void {
        watcher.closeFiles();
        closeFd(watcher.fd);
        watcher.fd = try open();
    }

    /// Watches `path`; `wait` marks `tag` when it changes.
    pub fn add(watcher: *Watcher, path: []const u8, tag: u32) Error!void {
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
                    .udata = tag,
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
                try watcher.tags.put(watcher.gpa, @intCast(rc), tag);
            },
            else => return error.Unsupported,
        }
        watcher.count += 1;
    }

    /// Waits up to `timeout_ms` for a change, and takes all the changes that came,
    /// setting `changed[tag]` for each. True if there was one.
    pub fn wait(watcher: *Watcher, timeout_ms: u32, changed: []bool) bool {
        switch (builtin.os.tag) {
            .macos => {
                var events: [64]c.Kevent = undefined;
                const timeout: c.timespec = .{ .sec = @intCast(timeout_ms / 1000), .nsec = @intCast(timeout_ms % 1000 * std.time.ns_per_ms) };
                var n = c.kevent(watcher.fd, &events, 0, &events, events.len, &timeout);
                if (n <= 0) return false;
                const none: c.timespec = .{ .sec = 0, .nsec = 0 };
                while (n > 0) : (n = c.kevent(watcher.fd, &events, 0, &events, events.len, &none)) {
                    for (events[0..@intCast(n)]) |event| mark(changed, event.udata);
                }
                return true;
            },
            .linux => {
                var fds = [_]posix.pollfd{.{ .fd = watcher.fd, .events = posix.POLL.IN, .revents = 0 }};
                const n = posix.poll(&fds, @intCast(timeout_ms)) catch return false;
                if (n == 0) return false;
                var buffer: [4096]u8 align(@alignOf(linux.inotify_event)) = undefined;
                while (true) {
                    const rc = linux.read(watcher.fd, &buffer, buffer.len);
                    if (linux.errno(rc) != .SUCCESS) break;
                    var at: usize = 0;
                    while (at + @sizeOf(linux.inotify_event) <= rc) {
                        const event: *const linux.inotify_event = @ptrCast(@alignCast(&buffer[at]));
                        if (watcher.tags.get(event.wd)) |tag| mark(changed, tag);
                        at += @sizeOf(linux.inotify_event) + event.len;
                    }
                }
                return true;
            },
            else => return false,
        }
    }

    fn closeFiles(watcher: *Watcher) void {
        for (watcher.files.items) |file| closeFd(file);
        watcher.files.clearRetainingCapacity();
        watcher.tags.clearRetainingCapacity();
        watcher.count = 0;
    }
};

fn mark(changed: []bool, tag: usize) void {
    if (tag < changed.len) changed[tag] = true;
}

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
    try testing.expectError(error.NotFound, watcher.add("no/such/path", 0));
    try watcher.add(dir, 0);
    try watcher.add(file, 1);
    var changed = [_]bool{ false, false };
    try testing.expect(!watcher.wait(50, &changed));

    try tmp.dir.writeFile(io, .{ .sub_path = "file", .data = "b" });
    try testing.expect(watcher.wait(1000, &changed));
    try testing.expect(changed[1]);
    try testing.expect(!watcher.wait(50, &changed));

    changed = .{ false, false };
    try tmp.dir.writeFile(io, .{ .sub_path = "new", .data = "c" });
    try testing.expect(watcher.wait(1000, &changed));
    try testing.expect(changed[0]);
    try tmp.dir.rename("new", tmp.dir, "file", io);
    try testing.expect(watcher.wait(1000, &changed));

    try watcher.clear();
    try tmp.dir.writeFile(io, .{ .sub_path = "other", .data = "d" });
    try testing.expect(!watcher.wait(50, &changed));
}
