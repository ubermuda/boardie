const std = @import("std");
const Smith = std.testing.Smith;
const odd = @import("odd");
const text = @import("text.zig");

test "fuzz text" {
    try std.testing.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var room: [400]u8 = undefined;
            const x = odd.mix(s, &room, &.{ " ", "\n", "\u{a0}", "\u{2003}", "\u{3000}", "é", "İ", "ß", "🐦", "\xe2", "\xe2\x80", "\xf0\x9f\x90", "\x80", "\xff", "\x00" });
            const trimmed = text.trim(x);
            try std.testing.expectEqualStrings(trimmed, text.trim(trimmed));
            const joined = try text.joined(a, x);
            try std.testing.expectEqualStrings(joined, try text.joined(a, joined));
            try std.testing.expect(joined.len <= x.len);
            const lower, const upper = .{ try text.lower(a, x), try text.upper(a, x) };
            if (text.savable(x)) for ([_][]const u8{ trimmed, joined, lower, upper, try text.short(a, x), text.atMost(x, s.value(u5)) }) |y| try std.testing.expect(text.savable(y));
        }
    }.f, .{});
}
