const std = @import("std");
const Io = std.Io;
const Smith = std.testing.Smith;
const t = std.testing;
const odd = @import("odd");
const pictures = @import("pictures.zig");

fn look(s: *Smith, kind: pictures.Kind, bytes: []const u8) !void {
    _ = pictures.quick(kind, bytes);
    const x = pictures.shrink(t.allocator, t.allocator, kind, bytes, s.value(bool)) orelse return;
    defer t.allocator.free(x);
    try t.expect(std.mem.startsWith(u8, x, "\xff\xd8"));
}

/// A width or a height that is mostly small enough to go on.
fn side(s: *Smith, comptime T: type) T {
    return if (s.boolWeighted(1, 7)) s.valueRangeAtMost(u8, 1, 40) else odd.number(s, T);
}

test "fuzz PNG" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [4096]u8 = undefined;
            var w: Io.Writer = .fixed(&room);
            w.writeAll("\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR") catch unreachable;
            w.writeInt(u32, side(s, u32), .big) catch unreachable;
            w.writeInt(u32, side(s, u32), .big) catch unreachable;
            const depth = if (s.boolWeighted(1, 7)) ([_]u8{ 1, 2, 4, 8, 16 })[s.index(5)] else s.value(u8);
            const color = if (s.boolWeighted(1, 7)) ([_]u8{ 0, 2, 3, 4, 6 })[s.index(5)] else s.value(u8);
            w.writeAll(&.{ depth, color, 0, 0, s.value(u2), 0, 0, 0, 0 }) catch unreachable;
            parts(s, &w) catch {};
            try look(s, .png, w.buffered());
        }

        fn parts(s: *Smith, w: *Io.Writer) !void {
            while (!s.eosWeightedSimple(7, 1)) {
                var data: [900]u8 = undefined;
                const name = ([_]*const [4]u8{ "PLTE", "tRNS", "eXIf", "IDAT", "IDAT", "IEND", "iCCP", "sRGB" })[s.index(8)];
                const some: []const u8 = switch (s.value(enum { any, exif, pixels })) {
                    .any => data[0..s.slice(&data)],
                    .exif => odd.mix(s, data[0..100], &.{ "MM\x00*\x00\x00\x00\x08", "II*\x00\x08\x00\x00\x00", "\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06", "\xff\xff\xff\xff", "\x00\x08" }),
                    // Not compressed, so that what the pixels are is up to the fuzzer.
                    .pixels => pixels: {
                        var z: Io.Writer = .fixed(&data);
                        z.writeAll("\x78\x01\x01") catch unreachable;
                        const n = s.valueRangeAtMost(u16, 0, 800);
                        z.writeInt(u16, n, .little) catch unreachable;
                        z.writeInt(u16, ~n, .little) catch unreachable;
                        s.bytes(data[z.end..][0..n]);
                        break :pixels data[0 .. z.end + n];
                    },
                };
                try w.writeInt(u32, if (s.boolWeighted(15, 1)) odd.number(s, u32) else @intCast(some.len), .big);
                try w.writeAll(name);
                try w.writeAll(some);
                try w.writeInt(u32, 0, .big);
            }
        }
    }.f, .{});
}

test "fuzz GIF" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [2000]u8 = undefined;
            var w: Io.Writer = .fixed(&room);
            w.writeAll("GIF89a") catch unreachable;
            const width, const height = .{ side(s, u16), side(s, u16) };
            w.writeInt(u16, width, .little) catch unreachable;
            w.writeInt(u16, height, .little) catch unreachable;
            const colors = s.value(u2);
            w.writeAll(&.{ if (s.boolWeighted(1, 7)) 0x80 | @as(u8, colors) else s.value(u8), 0, 0 }) catch unreachable;
            var table: [48]u8 = undefined;
            s.bytes(&table);
            w.writeAll(table[0 .. @as(usize, 6) << colors]) catch unreachable;
            parts(s, &w, width, height) catch {};
            try look(s, .gif, w.buffered());
        }

        fn parts(s: *Smith, w: *Io.Writer, width: u16, height: u16) !void {
            while (!s.eosWeightedSimple(3, 1)) switch (s.value(enum { image, extra, any })) {
                .image => {
                    const same = s.boolWeighted(1, 3);
                    try w.writeByte(0x2c);
                    for ([_]u16{ if (same) 0 else side(s, u16), if (same) 0 else side(s, u16), if (same) width else side(s, u16), if (same) height else side(s, u16) }) |x| try w.writeInt(u16, x, .little);
                    try w.writeAll(&.{ s.value(u8) & 0x47, if (s.boolWeighted(1, 7)) s.valueRangeAtMost(u8, 2, 8) else s.value(u8) });
                    while (!s.eosWeightedSimple(3, 1)) {
                        var b: [255]u8 = undefined;
                        const n = s.slice(&b);
                        try w.writeByte(@intCast(n));
                        try w.writeAll(b[0..n]);
                    }
                    try w.writeByte(0);
                },
                .extra => try w.writeAll(&.{ 0x21, 0xf9, 4, s.value(u8), 0, 0, s.value(u8), 0 }),
                .any => {
                    var b: [50]u8 = undefined;
                    try w.writeAll(odd.mix(s, &b, &.{ "\x3b", "\x00", "\x21", "\x2c", "\xff" }));
                },
            };
        }
    }.f, .{});
}

const Real = struct { pictures.Kind, []const u8 };
const real = [_]Real{
    .{ .jpeg, @embedFile("seeds/plain.jpg") },
    .{ .jpeg, @embedFile("seeds/progressive.jpg") },
    .{ .jpeg, @embedFile("seeds/gray.jpg") },
    .{ .jpeg, @embedFile("seeds/cmyk.jpg") },
    .{ .jpeg, @embedFile("seeds/colors.jpg") },
    .{ .webp, @embedFile("seeds/lossy.webp") },
    .{ .webp, @embedFile("seeds/lossless.webp") },
    .{ .webp, @embedFile("seeds/alpha.webp") },
    .{ .png, @embedFile("seeds/plain.png") },
    .{ .png, @embedFile("seeds/colors.png") },
    .{ .gif, @embedFile("seeds/plain.gif") },
};

test "real pictures" {
    for (real) |x| for ([_]bool{ false, true }) |face| {
        try t.expect(pictures.quick(x[0], x[1]));
        t.allocator.free(pictures.shrink(t.allocator, t.allocator, x[0], x[1], face) orelse return error.NoPicture);
    };
}

// JPEG and WebP are too much for a fuzzer to come up with, so it damages real ones.
test "fuzz damaged pictures" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            const kind, const from = real[s.index(real.len)];
            var room: [2000]u8 = undefined;
            @memcpy(room[0..from.len], from);
            var n = from.len;
            for (0..s.valueRangeAtMost(u8, 1, 6)) |_| {
                const at = s.index(n);
                switch (s.value(enum { byte, bit, two, cut, twice })) {
                    .byte => room[at] = odd.number(s, u8),
                    .bit => room[at] ^= @as(u8, 1) << s.value(u3),
                    .two => if (n - at >= 2) std.mem.writeInt(u16, room[at..][0..2], odd.number(s, u16), .big),
                    .cut => if (s.boolWeighted(3, 1)) {
                        n = @max(1, at);
                    },
                    .twice => {
                        const more = @min(n - at, s.valueRangeAtMost(u8, 1, 60), room.len - n);
                        @memmove(room[at + more ..][0 .. n - at], room[at..][0 .. n - at]);
                        n += more;
                    },
                }
            }
            try look(s, kind, room[0..n]);
        }
    }.f, .{});
}
