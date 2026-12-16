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

/// Now in UTC as "2026-01-31T09:15:00Z".
pub fn utcNow(io: Io) [20]u8 {
    return utc(Io.Clock.real.now(io).toSeconds());
}

/// Seconds since the epoch as "2026-01-31T09:15:00Z".
pub fn utc(secs: i64) [20]u8 {
    return (formatTime(secs) ++ "Z").*;
}

/// Local "2026-01-31T18:15:00", "2026-01-31 18:15:00" or "2026-01-31" in UTC, or
/// null if it is not such a time.
pub fn utcFromLocal(allocator: std.mem.Allocator, io: Io, local: []const u8) ?[20]u8 {
    if (local.len != 10 and local.len != 19) return null;
    var buf = "0000-00-00T00:00:00Z".*;
    @memcpy(buf[0..local.len], local);
    buf[10] = 'T';
    const secs = parseUtc(&buf) orelse return null;
    return utc(secs - utcOffset(allocator, io, secs));
}

/// "2026-01-31T09:15:00Z" as seconds since the epoch, or null if it is not such a time.
pub fn parseUtc(text: []const u8) ?i64 {
    if (text.len != 20 or text[10] != 'T' or text[19] != 'Z') return null;
    const year = std.fmt.parseInt(i64, text[0..4], 10) catch return null;
    const month = std.fmt.parseInt(i64, text[5..7], 10) catch return null;
    const day = std.fmt.parseInt(i64, text[8..10], 10) catch return null;
    const hour = std.fmt.parseInt(i64, text[11..13], 10) catch return null;
    const minutes = std.fmt.parseInt(i64, text[14..16], 10) catch return null;
    const second = std.fmt.parseInt(i64, text[17..19], 10) catch return null;
    return daysSinceEpoch(year, month, day) * 86400 + hour * 3600 + minutes * 60 + second;
}

/// Counts in years that start in March, so that a leap day is the last day.
fn daysSinceEpoch(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const months_since_march = @mod(month + 9, 12);
    const day_of_year = @divFloor(153 * months_since_march + 2, 5) + day - 1;
    const days_before_1970_03 = 719468;
    return y * 365 + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) + day_of_year - days_before_1970_03;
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

test parseUtc {
    for ([_]i64{ 0, 951782400, 1797206400 + 47109 }) |secs| {
        try std.testing.expectEqual(secs, parseUtc(&(formatTime(secs) ++ "Z").*));
    }
    try std.testing.expectEqual(null, parseUtc("2026-01-31 09:15:00"));
}

test format {
    try std.testing.expectEqualStrings("1970-01-01", &format(0));
    try std.testing.expectEqualStrings("2026-12-14", &format(1797206400));
}

test formatTime {
    try std.testing.expectEqualStrings("2026-12-14T13:05:09", &formatTime(1797206400 + 13 * 3600 + 5 * 60 + 9));
}
