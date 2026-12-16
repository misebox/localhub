const std = @import("std");
const Io = std.Io;

/// Today's date in local time as YYYY-MM-DD.
/// The offset comes from /etc/localtime; UTC is used if it cannot be read.
pub fn today(allocator: std.mem.Allocator, io: Io) [10]u8 {
    const now = Io.Clock.real.now(io).toSeconds();
    return format(now + utcOffset(allocator, io, now));
}

/// Current local time as YYYY-MM-DDTHH:MM:SS.
pub fn timestamp(allocator: std.mem.Allocator, io: Io) [19]u8 {
    const now = Io.Clock.real.now(io).toSeconds();
    return formatTime(now + utcOffset(allocator, io, now));
}

/// A time, in seconds since the epoch, as local "YYYY-MM-DD HH:MM".
pub fn minute(allocator: std.mem.Allocator, io: Io, secs: i64) [16]u8 {
    var buf = formatTime(secs + utcOffset(allocator, io, secs))[0..16].*;
    buf[10] = ' ';
    return buf;
}

fn formatTime(local_secs: i64) [19]u8 {
    const secs: u64 = @intCast(@max(local_secs, 0));
    const day_secs = (std.time.epoch.EpochSeconds{ .secs = secs }).getDaySeconds();
    var buf: [19]u8 = undefined;
    _ = std.fmt.bufPrint(&buf, "{s}T{d:0>2}:{d:0>2}:{d:0>2}", .{
        &format(local_secs),
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
        day_secs.getSecondsIntoMinute(),
    }) catch unreachable; // fixed width
    return buf;
}

fn format(local_secs: i64) [10]u8 {
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(local_secs, 0)) };
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    var buf: [10]u8 = undefined;
    _ = std.fmt.bufPrint(&buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
    }) catch unreachable; // 4-digit years fit exactly
    return buf;
}

fn utcOffset(allocator: std.mem.Allocator, io: Io, now: i64) i64 {
    const file = Io.Dir.openFileAbsolute(io, "/etc/localtime", .{}) catch return 0;
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(io, &buf);
    var tz = std.tz.Tz.parse(allocator, &reader.interface) catch return 0;
    defer tz.deinit();

    var offset: i64 = if (tz.timetypes.len > 0) tz.timetypes[0].offset else 0;
    for (tz.transitions) |t| {
        if (t.ts > now) break;
        offset = t.timetype.offset;
    }
    return offset;
}

test format {
    try std.testing.expectEqualStrings("1970-01-01", &format(0));
    try std.testing.expectEqualStrings("2026-12-14", &format(1797206400));
}

test formatTime {
    try std.testing.expectEqualStrings("2026-12-14T13:05:09", &formatTime(1797206400 + 13 * 3600 + 5 * 60 + 9));
}
