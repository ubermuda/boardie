//! Makes input for fuzz tests. Random bytes alone hardly get past the first check of anything, so this mixes
//! them with what the code looks for.
const std = @import("std");
const Smith = std.testing.Smith;

/// A number, often at one of the ends. Between them, a mistake there would hardly ever show.
pub fn number(s: *Smith, comptime T: type) T {
    const most = std.math.maxInt(T);
    return switch (s.value(enum { small, large, half, any })) {
        .small => s.value(u4),
        .large => most - @as(T, s.value(u4)),
        .half => most / 2 - 7 + @as(T, s.value(u4)),
        .any => s.value(T),
    };
}

/// Some of the words given, with a few random bytes in between.
pub fn mix(s: *Smith, room: []u8, words: []const []const u8) []u8 {
    var n: usize = 0;
    while (!s.eosWeightedSimple(15, 1)) {
        var b: [16]u8 = undefined;
        const x = if (s.boolWeighted(3, 1)) b[0..s.slice(&b)] else words[s.index(words.len)];
        if (x.len > room.len - n) break;
        @memcpy(room[n..][0..x.len], x);
        n += x.len;
    }
    return room[0..n];
}

/// Text that says how long its pieces are, as in HTTP. The sizes aren't always right.
pub fn pieces(s: *Smith, w: *std.Io.Writer) std.Io.Writer.Error!void {
    while (!s.eosWeightedSimple(7, 1)) switch (s.value(enum { good, wrong, words })) {
        .good => {
            var b: [40]u8 = undefined;
            const x = b[0..s.slice(&b)];
            try w.print("{x}\r\n{s}\r\n", .{ x.len, x });
        },
        .wrong => try w.print("{x}\r\n", .{number(s, u64)}),
        .words => {
            var b: [100]u8 = undefined;
            try w.writeAll(mix(s, &b, &.{ "\r\n", "0\r\n", ";", "\n", "a: b\r\n", "-1", "+", "_" }));
        },
    };
    if (s.value(bool)) try w.writeAll("0\r\n\r\n");
}
