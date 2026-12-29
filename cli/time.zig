//! RFC 3339 as used by Boardie and existing login files.
const std = @import("std");
const c = @import("main.zig");
const epoch = std.time.epoch;
pub fn now() i64 {
    return std.Io.Clock.real.now(c.io).toSeconds();
}
pub fn format(seconds: i64) c.S {
    const sec = epoch.EpochSeconds{ .secs = @intCast(@max(0, seconds)) };
    const year = sec.getEpochDay().calculateYearDay();
    const date = year.calculateMonthDay();
    const time = sec.getDaySeconds();
    return c.fmt("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ year.year, @backingInt(date.month), date.day_index + 1, time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute() });
}
fn decimal(s: c.S) i64 {
    return std.fmt.parseInt(u16, s, 10) catch 0;
}
pub fn parse(s: c.S) i64 {
    if (s.len < 19) return 0;
    const year = decimal(s[0..4]);
    const month = decimal(s[5..7]);
    if (year < 1970 or month < 1 or month > 12) return 0;
    var days = decimal(s[8..10]) - 1;
    for (1970..@intCast(year)) |y| days += epoch.getDaysInYear(@intCast(y));
    for (1..@intCast(month)) |m| days += epoch.getDaysInMonth(@intCast(year), @fromBackingInt(@intCast(m)));
    var sec = days * 86400 + decimal(s[11..13]) * 3600 + decimal(s[14..16]) * 60 + decimal(s[17..19]);
    const zone = s[s.len - 6 ..];
    if (zone[0] == '+' or zone[0] == '-') {
        const delta = decimal(zone[1..3]) * 3600 + decimal(zone[4..6]) * 60;
        sec += if (zone[0] == '+') -delta else delta;
    }
    return sec;
}
test "old sign-ins can have offsets and fractional seconds" {
    try std.testing.expectEqual(parse("2024-02-29T17:30:02Z"), parse("2024-02-29T12:30:02.875-05:00"));
    try std.testing.expectEqual(@as(i64, 0), parse("1970-01-01T00:00:00Z"));
}

pub fn milliseconds(s: c.S) i64 {
    var result = parse(s) * 1000;
    if (s.len <= 20 or s[19] != '.') return result;
    var scale: i64 = 100;
    for (s[20..]) |digit| {
        if (!std.ascii.isDigit(digit) or scale == 0) break;
        result += @as(i64, digit - '0') * scale;
        scale = @divTrunc(scale, 10);
    }
    return result;
}
test "events on opposite sides of the quiet interval" {
    try std.testing.expectEqual(@as(i64, 2500), milliseconds("2025-12-28T11:00:02.901987Z") - milliseconds("2025-12-28T11:00:00.401Z"));
}
