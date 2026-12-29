//! Small versions of images. They are read row by row, so a large one takes little memory: only what is
//! small in the end is kept, except for a few kinds of files that can't be read in order.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;
const eql = std.mem.eql;

pub const size = 480;
/// Enough for the largest circle that shows somebody.
const face_size = 208;
const most_pixels = 25_000_000;
/// No JPEG or GIF can be wider than this.
const most_side = 65_535;
/// Images that need more than this to open just get no preview.
const most_memory = 60 << 20;

pub const Kind = enum {
    jpeg,
    png,
    gif,
    webp,

    /// The kinds that browsers can safely show.
    pub fn of(media_type: []const u8) ?Kind {
        return std.meta.stringToEnum(Kind, std.mem.cutPrefix(u8, media_type, "image/") orelse return null);
    }
};

const Error = error{ BadImage, OutOfMemory, ReadFailed, WriteFailed, EndOfStream };

/// Returns a small JPEG, or nothing when the image is broken or too large. A face is a square from the
/// middle of the image.
pub fn shrink(work: Allocator, gpa: Allocator, kind: Kind, bytes: []const u8, face: bool) ?[]u8 {
    var arena: std.heap.ArenaAllocator = .init(work);
    defer arena.deinit();
    return make(gpa, arena.allocator(), kind, bytes, face) catch null;
}

/// Whether it says that it has few pixels, which take little time and memory.
pub fn quick(kind: Kind, b: []const u8) bool {
    const width: usize, const height: usize = switch (kind) {
        .png => if (b.len < 24) return true else .{ std.mem.readInt(u32, b[16..20], .big), std.mem.readInt(u32, b[20..24], .big) },
        .gif => if (b.len < 10) return true else .{ std.mem.readInt(u16, b[6..8], .little), std.mem.readInt(u16, b[8..10], .little) },
        .webp => webp: {
            var w: c_int = 0;
            var h: c_int = 0;
            var lossless: c_int = 0;
            if (c.boardie_webp_size(b.ptr, b.len, &w, &h, &lossless) == 0) return true;
            break :webp .{ @intCast(w), @intCast(h) };
        },
        .jpeg => jpeg: {
            var i: usize = 2;
            while (i + 9 <= b.len) {
                if (b[i] != 0xff) return false;
                switch (b[i + 1]) {
                    0xff => i += 1,
                    0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf => break :jpeg .{ std.mem.readInt(u16, b[i + 7 ..][0..2], .big), std.mem.readInt(u16, b[i + 5 ..][0..2], .big) },
                    else => i += 2 + @as(usize, std.mem.readInt(u16, b[i + 2 ..][0..2], .big)),
                }
            }
            return true;
        },
    };
    return width *| height <= 2_000_000;
}

fn make(gpa: Allocator, a: Allocator, kind: Kind, bytes: []const u8, face: bool) Error![]u8 {
    var small = try switch (kind) {
        .jpeg => jpeg(a, bytes),
        .png => png(a, bytes),
        .gif => gif(a, bytes),
        .webp => webp(a, bytes),
    };
    if (face) small = try square(a, small);
    var out: ?[*]u8 = null;
    var length: c_ulong = 0;
    if (c.boardie_write_jpeg(small.pixels.ptr, @intCast(small.width), @intCast(small.height), 82, &out, &length) == 0) return error.BadImage;
    defer std.c.free(out);
    return gpa.dupe(u8, out.?[0..length]);
}

/// The middle of an image at the size of a face. Each pixel is a mean of those around it, in which the
/// closest ones count most.
fn square(a: Allocator, s: Small) Allocator.Error!Small {
    const side = @min(s.width, s.height);
    const left, const top = .{ (s.width - side) / 2, (s.height - side) / 2 };
    const each = @as(f32, @floatFromInt(side)) / face_size;
    const reach = @max(1, each);
    const Part = struct { from: usize, weights: []const f32 };
    const parts = try a.alloc(Part, face_size);
    for (parts, 0..) |*p, i| {
        const middle = (@as(f32, @floatFromInt(i)) + 0.5) * each - 0.5;
        const from: usize = @trunc(@max(0, @ceil(middle - reach)));
        const to = @min(side - 1, @as(usize, @trunc(@floor(middle + reach))));
        const weights = try a.alloc(f32, to - from + 1);
        var sum: f32 = 0;
        for (weights, from..) |*w, x| {
            w.* = @max(0.0001, 1 - @abs(@as(f32, @floatFromInt(x)) - middle) / reach);
            sum += w.*;
        }
        for (weights) |*w| w.* /= sum;
        p.* = .{ .from = from, .weights = weights };
    }
    const out: Small = .{ .width = face_size, .height = face_size, .pixels = try a.alloc(u8, face_size * face_size * 3) };
    for (parts, 0..) |row, y| for (parts, 0..) |column, x| {
        var sum: [3]f32 = @splat(0);
        for (row.weights, row.from..) |wy, from_y| for (column.weights, column.from..) |wx, from_x| {
            for (&sum, s.pixels[((top + from_y) * s.width + left + from_x) * 3 ..][0..3]) |*t, v| t.* += wy * wx * @as(f32, @floatFromInt(v));
        };
        for (out.pixels[(y * face_size + x) * 3 ..][0..3], sum) |*o, v| o.* = @trunc(@min(255, v + 0.5));
    };
    return out;
}

const c = struct {
    const Reader = extern struct {
        context: *Photo,
        start: *const fn (*Photo, c_int, c_int, c_int, c_int, c_int, c_int) callconv(.c) c_int,
        row: *const fn (*Photo, [*]const u8) callconv(.c) void,
        extra: *const fn (*Photo, c_int, [*]const u8, c_uint) callconv(.c) void,
    };
    extern fn boardie_read_jpeg(bytes: [*]const u8, length: usize, needed: c_int, memory: c_long, to: *const Reader) c_int;
    extern fn boardie_write_jpeg(pixels: [*]const u8, width: c_int, height: c_int, quality: c_int, out: *?[*]u8, length: *c_ulong) c_int;
    extern fn boardie_webp_size(bytes: [*]const u8, length: usize, width: *c_int, height: *c_int, lossless: *c_int) c_int;
    extern fn boardie_read_webp(bytes: [*]const u8, length: usize, width: c_int, height: c_int, out: [*]u8) c_int;

    // Little CMS, for the colors.
    const Profile = opaque {};
    const Transform = opaque {};
    extern fn cmsOpenProfileFromMem(bytes: [*]const u8, length: u32) ?*Profile;
    extern fn cmsCreate_sRGBProfile() ?*Profile;
    extern fn cmsCloseProfile(p: *Profile) c_int;
    extern fn cmsGetColorSpace(p: *Profile) u32;
    extern fn cmsCreateTransform(from: *Profile, format: u32, to: *Profile, to_format: u32, intent: u32, flags: u32) ?*Transform;
    extern fn cmsDoTransform(t: *Transform, from: [*]const u8, to: [*]u8, pixels: u32) void;
    extern fn cmsDeleteTransform(t: *Transform) void;
};

/// An image with three bytes for each pixel.
const Small = struct { width: usize, height: usize, pixels: []u8 };

fn check(width: usize, height: usize) error{BadImage}!void {
    if (width == 0 or height == 0 or @max(width, height) > most_side or width > most_pixels / height) return error.BadImage;
}

/// The size of the small version.
fn fit(width: usize, height: usize) [2]usize {
    if (width <= size and height <= size) return .{ width, height };
    const shape = @as(f64, @floatFromInt(width)) / @as(f64, @floatFromInt(height));
    if (shape > 1) return .{ size, @max(1, @as(usize, @trunc(size / shape))) };
    return .{ @max(1, @as(usize, @trunc(size * shape))), size };
}

/// Makes rows smaller as they come in: each pixel of the small image is the mean of those it covers.
const Shrinker = struct {
    width: usize,
    height: usize,
    /// How many numbers each pixel has. With four, the last one says how much it covers what is behind it.
    channels: usize,
    clear: bool,
    columns: []const Range,
    rows: []const Range,
    sums: []f32,
    row: []f32,
    y: usize = 0,
    /// The first row of the small image that isn't finished.
    at: usize = 0,

    const Range = struct {
        from: usize,
        to: usize,

        fn all(a: Allocator, small: usize, large: usize) Allocator.Error![]const Range {
            const out = try a.alloc(Range, small);
            const each = @as(f64, @floatFromInt(large)) / @as(f64, @floatFromInt(small));
            const half = @max(1, each) / 2;
            for (out, 0..) |*x, i| {
                const middle = (@as(f64, @floatFromInt(i)) + 0.5) * each - 0.5;
                const last: usize = @min(large - 1, @as(usize, @trunc(@floor(middle + half))));
                x.* = .{ .from = @min(last, @as(usize, @trunc(@max(0, @ceil(middle - half))))), .to = last + 1 };
            }
            return out;
        }
    };

    fn init(a: Allocator, to: [2]usize, width: usize, height: usize, channels: usize, clear: bool) Allocator.Error!Shrinker {
        const s: Shrinker = .{
            .width = to[0],
            .height = to[1],
            .channels = channels,
            .clear = clear,
            .columns = try Range.all(a, to[0], width),
            .rows = try Range.all(a, to[1], height),
            .sums = try a.alloc(f32, to[0] * to[1] * channels),
            .row = try a.alloc(f32, to[0] * channels),
        };
        @memset(s.sums, 0);
        return s;
    }

    fn add(s: *Shrinker, pixels: []const u8) void {
        const n = s.channels;
        for (s.columns, 0..) |range, x| {
            var sum: [4]f32 = @splat(0);
            var i = range.from * n;
            const end = range.to * n;
            if (s.clear) {
                while (i < end) : (i += 4) {
                    const share: f32 = @floatFromInt(pixels[i + 3]);
                    for (sum[0..3], pixels[i..][0..3]) |*t, p| t.* += @as(f32, @floatFromInt(p)) * share;
                    sum[3] += share;
                }
            } else while (i < end) : (i += n) {
                for (sum[0..n], pixels[i..][0..n]) |*t, p| t.* += @floatFromInt(p);
            }
            const count: f32 = @floatFromInt(range.to - range.from);
            for (s.row[x * n ..][0..n], sum[0..n]) |*t, v| t.* = v / count;
        }
        while (s.at < s.height and s.rows[s.at].to <= s.y) s.at += 1;
        for (s.rows[s.at..], s.at..) |range, y| {
            if (range.from > s.y) break;
            if (range.to > s.y) for (s.sums[y * s.row.len ..][0..s.row.len], s.row) |*t, v| {
                t.* += v;
            };
        }
        s.y += 1;
    }

    /// The means, on white where they are see-through.
    fn finish(s: *const Shrinker, a: Allocator) Allocator.Error![]u8 {
        const n: usize = if (s.clear) 3 else s.channels;
        const out = try a.alloc(u8, s.width * s.height * n);
        for (s.rows, 0..) |range, y| {
            const count: f32 = @floatFromInt(range.to - range.from);
            for (0..s.width) |x| {
                const from = s.sums[(y * s.width + x) * s.channels ..][0..s.channels];
                const share = if (s.clear) from[3] / count else 0;
                for (out[(y * s.width + x) * n ..][0..n], from[0..n]) |*o, v|
                    o.* = @trunc(std.math.clamp((if (s.clear) v / count / 255 + 255 - share else v / count) + 0.5, 0, 255));
            }
        }
        return out;
    }

    fn done(s: *const Shrinker, a: Allocator) Allocator.Error!Small {
        return .{ .width = s.width, .height = s.height, .pixels = try s.finish(a) };
    }
};

// JPEG

const Photo = struct {
    a: Allocator,
    shrinker: ?Shrinker = null,
    channels: usize = 0,
    width: usize = 0,
    inverted: bool = false,
    way: u8 = 1,
    profile: std.ArrayList(u8) = .empty,
    failed: ?Error = null,

    fn start(p: *Photo, width: c_int, height: c_int, wide: c_int, high: c_int, channels: c_int, inverted: c_int) callconv(.c) c_int {
        p.begin(@intCast(width), @intCast(height), @intCast(wide), @intCast(high), @intCast(channels)) catch |e| {
            p.failed = e;
            return 0;
        };
        p.inverted = inverted != 0;
        return 1;
    }

    fn begin(p: *Photo, width: usize, height: usize, wide: usize, high: usize, channels: usize) Error!void {
        try check(width, height);
        p.channels, p.width = .{ channels, wide };
        p.shrinker = try .init(p.a, fit(width, height), wide, high, channels, false);
    }

    fn row(p: *Photo, pixels: [*]const u8) callconv(.c) void {
        p.shrinker.?.add(pixels[0 .. p.width * p.channels]);
    }

    fn extra(p: *Photo, marker: c_int, bytes: [*]const u8, length: c_uint) callconv(.c) void {
        const b = bytes[0..length];
        if (marker == 1) if (std.mem.cutPrefix(u8, b, "Exif\x00\x00")) |x| {
            p.way = direction(x) orelse p.way;
        };
        // A profile comes in pieces, with the number of the piece and how many there are.
        if (marker == 2) if (std.mem.cutPrefix(u8, b, "ICC_PROFILE\x00")) |x| if (x.len > 2) p.profile.appendSlice(p.a, x[2..]) catch {
            p.failed = error.OutOfMemory;
        };
    }
};

fn jpeg(a: Allocator, bytes: []const u8) Error!Small {
    var p: Photo = .{ .a = a };
    // Twice the size, so there is something left to take the mean of.
    const read = c.boardie_read_jpeg(bytes.ptr, bytes.len, 2 * size, most_memory, &.{ .context = &p, .start = Photo.start, .row = Photo.row, .extra = Photo.extra });
    if (p.failed) |e| return e;
    if (read == 0) return error.BadImage;
    const s = &p.shrinker.?;
    const pixels = try s.finish(a);
    if (p.inverted) for (pixels) |*x| {
        x.* = 255 - x.*;
    };
    const small: Small = .{ .width = s.width, .height = s.height, .pixels = if (p.channels == 4) try a.alloc(u8, s.width * s.height * 3) else pixels };
    if (!standard(p.profile.items, p.channels, pixels, small.pixels) and p.channels == 4) {
        for (0..s.width * s.height) |i| {
            const white = 255 - @as(u32, pixels[i * 4 + 3]);
            for (small.pixels[i * 3 ..][0..3], pixels[i * 4 ..][0..3]) |*o, ink| o.* = @intCast((255 - @as(u32, ink)) * white / 255);
        }
    }
    return upright(a, small, p.way);
}

/// Brings the colors to what browsers expect.
fn standard(profile: []const u8, channels: usize, from: []const u8, to: []u8) bool {
    if (profile.len == 0) return false;
    const p = c.cmsOpenProfileFromMem(profile.ptr, @intCast(profile.len)) orelse return false;
    defer _ = c.cmsCloseProfile(p);
    const kind = if (channels == 4) "CMYK" else "RGB ";
    if (c.cmsGetColorSpace(p) != std.mem.readInt(u32, kind, .big)) return false;
    const usual = c.cmsCreate_sRGBProfile() orelse return false;
    defer _ = c.cmsCloseProfile(usual);
    // Eight bits for each of three or four channels.
    const rgb = 4 << 16 | 3 << 3 | 1;
    const cmyk = 6 << 16 | 4 << 3 | 1;
    // Relative colors, and black stays black.
    const t = c.cmsCreateTransform(p, if (channels == 4) cmyk else rgb, usual, rgb, 1, 0x2000) orelse return false;
    defer c.cmsDeleteTransform(t);
    c.cmsDoTransform(t, from.ptr, to.ptr, @intCast(to.len / 3));
    return true;
}

/// How the camera was held, from what it wrote about the photo.
fn direction(b: []const u8) ?u8 {
    if (b.len < 8) return null;
    const order: std.lang.Endian = if (eql(u8, b[0..2], "MM")) .big else .little;
    const at = std.mem.readInt(u32, b[4..8], order);
    if (at > b.len - 2) return null;
    const count = std.mem.readInt(u16, b[at..][0..2], order);
    for (0..count) |i| {
        const from = at + 2 + i * 12;
        if (from + 12 > b.len) return null;
        if (std.mem.readInt(u16, b[from..][0..2], order) != 0x0112) continue;
        const way = std.mem.readInt(u16, b[from + 8 ..][0..2], order);
        return if (way >= 1 and way <= 8) @intCast(way) else null;
    }
    return null;
}

/// Turns an image the way that the camera was held.
fn upright(a: Allocator, s: Small, way: u8) Allocator.Error!Small {
    if (way < 2 or way > 8) return s;
    const w, const h = .{ s.width, s.height };
    const turned = way >= 5;
    const out: Small = .{ .width = if (turned) h else w, .height = if (turned) w else h, .pixels = try a.alloc(u8, s.pixels.len) };
    for (0..out.height) |y| for (0..out.width) |x| {
        const from_x, const from_y = switch (way) {
            2 => .{ w - 1 - x, y },
            3 => .{ w - 1 - x, h - 1 - y },
            4 => .{ x, h - 1 - y },
            5 => .{ y, x },
            6 => .{ y, h - 1 - x },
            7 => .{ w - 1 - y, h - 1 - x },
            else => .{ w - 1 - y, x },
        };
        out.pixels[(y * out.width + x) * 3 ..][0..3].* = s.pixels[(from_y * w + from_x) * 3 ..][0..3].*;
    };
    return out;
}

// WebP

fn webp(a: Allocator, bytes: []const u8) Error!Small {
    var w: c_int = 0;
    var h: c_int = 0;
    var lossless: c_int = 0;
    if (c.boardie_webp_size(bytes.ptr, bytes.len, &w, &h, &lossless) == 0) return error.BadImage;
    const width: usize, const height: usize = .{ @intCast(w), @intCast(h) };
    try check(width, height);
    if (lossless != 0 and width * height * 5 > most_memory) return error.BadImage;
    const to = fit(width, height);
    const pixels = try a.alloc(u8, to[0] * to[1] * 4);
    if (c.boardie_read_webp(bytes.ptr, bytes.len, @intCast(to[0]), @intCast(to[1]), pixels.ptr) == 0) return error.BadImage;
    var s: Shrinker = try .init(a, to, to[0], to[1], 4, true);
    for (0..to[1]) |y| s.add(pixels[y * to[0] * 4 ..][0 .. to[0] * 4]);
    return s.done(a);
}

// PNG

/// What is in the parts of a PNG with one name, one after the other.
const Parts = struct {
    rest: []const u8,
    left: []const u8 = "",
    reader: Io.Reader,

    fn init(rest: []const u8, buffer: []u8) Parts {
        return .{ .rest = rest, .reader = .{ .vtable = &.{ .stream = stream }, .buffer = buffer, .seek = 0, .end = 0 } };
    }

    fn stream(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        const p: *Parts = @alignCast(@fieldParentPtr("reader", r));
        while (p.left.len == 0) {
            const x = part(&p.rest) orelse return error.EndOfStream;
            if (!eql(u8, x.name, "IDAT")) return error.EndOfStream;
            p.left = x.data;
        }
        const n = try w.write(limit.sliceConst(p.left));
        p.left = p.left[n..];
        return n;
    }

    fn part(rest: *[]const u8) ?struct { name: []const u8, data: []const u8 } {
        const b = rest.*;
        if (b.len < 12) return null;
        const length = std.mem.readInt(u32, b[0..4], .big);
        if (length > b.len - 12) return null;
        rest.* = b[12 + length ..];
        return .{ .name = b[4..8], .data = b[8..][0..length] };
    }
};

const Png = struct {
    width: usize,
    height: usize,
    depth: u5,
    color: enum(u8) { gray = 0, rgb = 2, palette = 3, gray_clear = 4, rgb_clear = 6 },
    colors: [256][4]u8 = @splat(.{ 0, 0, 0, 255 }),
    colors_len: usize = 0,
    /// The one color that is see-through.
    hidden: ?[3]u16 = null,

    fn samples(p: *const Png) usize {
        return switch (p.color) {
            .gray, .palette => 1,
            .gray_clear => 2,
            .rgb => 3,
            .rgb_clear => 4,
        };
    }

    fn rowBytes(p: *const Png, width: usize) usize {
        return (width * p.samples() * p.depth + 7) / 8;
    }

    /// Four bytes for each pixel of a row.
    fn spread(p: *const Png, row: []const u8, out: []u8) error{BadImage}!void {
        const n = p.samples();
        for (0..out.len / 4) |x| {
            var v: [4]u16 = undefined;
            for (v[0..n], x * n..) |*o, i| o.* = switch (p.depth) {
                16 => std.mem.readInt(u16, row[i * 2 ..][0..2], .big),
                8 => row[i],
                else => (row[i * p.depth / 8] >> @intCast(8 - p.depth - i * p.depth % 8)) & ((@as(u8, 1) << @intCast(p.depth)) - 1),
            };
            const o = out[x * 4 ..][0..4];
            switch (p.color) {
                .palette => {
                    if (v[0] >= p.colors_len) return error.BadImage;
                    o.* = p.colors[v[0]];
                },
                .gray, .gray_clear => {
                    const g = p.byte(v[0]);
                    const hidden = if (p.hidden) |h| h[0] == v[0] else false;
                    o.* = .{ g, g, g, if (p.color == .gray_clear) p.byte(v[1]) else if (hidden) 0 else 255 };
                },
                .rgb, .rgb_clear => {
                    const hidden = if (p.hidden) |h| eql(u16, &h, v[0..3]) else false;
                    o.* = .{ p.byte(v[0]), p.byte(v[1]), p.byte(v[2]), if (p.color == .rgb_clear) p.byte(v[3]) else if (hidden) 0 else 255 };
                },
            }
        }
    }

    fn byte(p: *const Png, v: u16) u8 {
        return switch (p.depth) {
            16 => @intCast(v >> 8),
            8 => @intCast(v),
            else => @intCast(v * 255 / ((@as(u16, 1) << @intCast(p.depth)) - 1)),
        };
    }
};

/// Each byte of a row says how it differs from the ones before and above it.
fn unfilter(kind: u8, row: []u8, above: []const u8, step: usize) error{BadImage}!void {
    switch (kind) {
        0 => {},
        1 => for (step..@max(step, row.len)) |i| {
            row[i] +%= row[i - step];
        },
        2 => for (row, above) |*x, up| {
            x.* +%= up;
        },
        3 => for (row, 0..) |*x, i| {
            const left: u16 = if (i >= step) row[i - step] else 0;
            x.* +%= @intCast((left + above[i]) / 2);
        },
        4 => for (row, 0..) |*x, i| {
            const left: i16 = if (i >= step) row[i - step] else 0;
            const up: i16 = above[i];
            const corner: i16 = if (i >= step) above[i - step] else 0;
            const guess = left + up - corner;
            const from_left, const from_up, const from_corner = .{ @abs(guess - left), @abs(guess - up), @abs(guess - corner) };
            x.* +%= @intCast(if (from_left <= from_up and from_left <= from_corner) left else if (from_up <= from_corner) up else corner);
        },
        else => return error.BadImage,
    }
}

fn png(a: Allocator, bytes: []const u8) Error!Small {
    if (bytes.len < 8) return error.BadImage;
    var rest = bytes[8..];
    const head = Parts.part(&rest) orelse return error.BadImage;
    if (!eql(u8, head.name, "IHDR") or head.data.len != 13) return error.BadImage;
    const h = head.data;
    var p: Png = .{
        .width = std.mem.readInt(u32, h[0..4], .big),
        .height = std.mem.readInt(u32, h[4..8], .big),
        .depth = std.math.cast(u5, h[8]) orelse return error.BadImage,
        .color = std.enums.fromInt(@FieldType(Png, "color"), h[9]) orelse return error.BadImage,
    };
    const fits = switch (p.depth) {
        1, 2, 4 => p.color == .gray or p.color == .palette,
        8 => true,
        16 => p.color != .palette,
        else => false,
    };
    if (!fits or h[10] != 0 or h[11] != 0 or h[12] > 1) return error.BadImage;
    try check(p.width, p.height);
    const pieces = h[12] == 1;
    // Two rows as they are in the file, and one with all colors. One that comes in pieces is there as a whole.
    if (p.rowBytes(p.width) * 2 + p.width * 4 + (if (pieces) p.width * p.height * 4 else 0) > most_memory) return error.BadImage;
    // A photo that was saved as a PNG can still have the direction in it. Browsers turn the original, so
    // the small version has to match. Only the start is searched, as in Go.
    var way: ?u8 = null;
    while (true) {
        const before = rest;
        const x = Parts.part(&rest) orelse return error.BadImage;
        if (eql(u8, x.name, "PLTE")) {
            p.colors_len = x.data.len / 3;
            if (p.colors_len > 256 or x.data.len % 3 != 0) return error.BadImage;
            for (p.colors[0..p.colors_len], 0..) |*o, i| o[0..3].* = x.data[i * 3 ..][0..3].*;
        } else if (eql(u8, x.name, "tRNS")) switch (p.color) {
            .palette => {
                if (x.data.len > 256) return error.BadImage;
                for (x.data, 0..) |v, i| p.colors[i][3] = v;
            },
            .gray, .rgb => {
                if (x.data.len < p.samples() * 2) return error.BadImage;
                p.hidden = @splat(0);
                for (p.hidden.?[0..p.samples()], 0..) |*o, i| o.* = std.mem.readInt(u16, x.data[i * 2 ..][0..2], .big);
            },
            else => return error.BadImage,
        } else if (eql(u8, x.name, "eXIf")) {
            if (way == null and bytes.len - rest.len <= 1 << 20) way = direction(x.data) orelse 1;
        } else if (eql(u8, x.name, "IDAT")) {
            rest = before;
            break;
        }
    }
    if (p.color == .palette and p.colors_len == 0) return error.BadImage;

    var parts: Parts = .init(rest, try a.alloc(u8, 4096));
    var z: flate.Decompress = .init(&parts.reader, .zlib, try a.alloc(u8, flate.max_window_len));
    const step = @max(1, p.samples() * p.depth / 8);
    var row = try a.alloc(u8, p.rowBytes(p.width));
    var above = try a.alloc(u8, row.len);
    const wide = try a.alloc(u8, p.width * 4);
    var s: Shrinker = try .init(a, fit(p.width, p.height), p.width, p.height, 4, true);
    if (!pieces) {
        @memset(above, 0);
        for (0..p.height) |_| {
            const filter = try z.reader.takeByte();
            try z.reader.readSliceAll(row);
            try unfilter(filter, row, above, step);
            try p.spread(row, wide);
            s.add(wide);
            std.mem.swap([]u8, &row, &above);
        }
        return upright(a, try s.done(a), way orelse 1);
    }
    // It comes as seven images, from coarse to fine: where each one starts, and how far apart its pixels are.
    const all = try a.alloc(u8, p.width * p.height * 4);
    for ([_][4]usize{ .{ 0, 0, 8, 8 }, .{ 4, 0, 8, 8 }, .{ 0, 4, 4, 8 }, .{ 2, 0, 4, 4 }, .{ 0, 2, 2, 4 }, .{ 1, 0, 2, 2 }, .{ 0, 1, 1, 2 } }) |x| {
        if (p.width <= x[0] or p.height <= x[1]) continue;
        const across = (p.width - x[0] + x[2] - 1) / x[2];
        @memset(above, 0);
        var y = x[1];
        while (y < p.height) : (y += x[3]) {
            const some = p.rowBytes(across);
            const filter = try z.reader.takeByte();
            try z.reader.readSliceAll(row[0..some]);
            try unfilter(filter, row[0..some], above[0..some], step);
            try p.spread(row[0..some], wide[0 .. across * 4]);
            for (0..across) |i| all[(y * p.width + x[0] + i * x[2]) * 4 ..][0..4].* = wide[i * 4 ..][0..4].*;
            std.mem.swap([]u8, &row, &above);
        }
    }
    for (0..p.height) |y| s.add(all[y * p.width * 4 ..][0 .. p.width * 4]);
    return upright(a, try s.done(a), way orelse 1);
}

// GIF

/// Reads the first image of an animation.
fn gif(a: Allocator, bytes: []const u8) Error!Small {
    var r: Io.Reader = .fixed(bytes);
    const head = try r.takeArray(13);
    if (!eql(u8, head[0..3], "GIF")) return error.BadImage;
    const full_width, const full_height = .{ std.mem.readInt(u16, head[6..8], .little), std.mem.readInt(u16, head[8..10], .little) };
    var colors: []const u8 = "";
    if (head[10] & 0x80 != 0) colors = try r.take(@as(usize, 3) << @intCast((head[10] & 7) + 1));
    var clear: ?u8 = null;
    while (true) switch (try r.takeByte()) {
        // Something about what follows. One of these says which color is see-through.
        0x21 => {
            const kind = try r.takeByte();
            while (true) {
                const n = try r.takeByte();
                if (n == 0) break;
                const x = try r.take(n);
                if (kind == 0xf9 and n >= 4) clear = if (x[0] & 1 != 0) x[3] else null;
            }
        },
        0x2c => break,
        else => return error.BadImage,
    };
    const about = try r.takeArray(9);
    const left, const top = .{ std.mem.readInt(u16, about[0..2], .little), std.mem.readInt(u16, about[2..4], .little) };
    const width: usize, const height: usize = .{ std.mem.readInt(u16, about[4..6], .little), std.mem.readInt(u16, about[6..8], .little) };
    try check(width, height);
    if (left + width > full_width or top + height > full_height) return error.BadImage;
    if (about[8] & 0x80 != 0) colors = try r.take(@as(usize, 3) << @intCast((about[8] & 7) + 1));

    var s: Shrinker = try .init(a, fit(width, height), width, height, 4, true);
    const wide = try a.alloc(u8, width * 4);
    var codes: Codes = .{ .r = &r, .start = std.math.cast(u4, try r.takeByte()) orelse return error.BadImage };
    if (codes.start < 2 or codes.start > 8) return error.BadImage;
    codes.reset();
    const spread = struct {
        fn row(out: []u8, in: []const u8, list: []const u8, hidden: ?u8) error{BadImage}!void {
            for (in, 0..) |i, x| {
                if (@as(usize, i) * 3 >= list.len) return error.BadImage;
                out[x * 4 ..][0..4].* = .{ list[@as(usize, i) * 3], list[@as(usize, i) * 3 + 1], list[@as(usize, i) * 3 + 2], if (hidden == i) 0 else 255 };
            }
        }
    }.row;
    if (about[8] & 0x40 == 0) {
        const row = try a.alloc(u8, width);
        for (0..height) |_| {
            try codes.read(row);
            try spread(wide, row, colors, clear);
            s.add(wide);
        }
        return s.done(a);
    }
    // Every eighth row comes first, and then the ones in between.
    const all = try a.alloc(u8, width * height);
    for ([_][2]usize{ .{ 0, 8 }, .{ 4, 8 }, .{ 2, 4 }, .{ 1, 2 } }) |x| {
        var y = x[0];
        while (y < height) : (y += x[1]) try codes.read(all[y * width ..][0..width]);
    }
    for (0..height) |y| {
        try spread(wide, all[y * width ..][0..width], colors, clear);
        s.add(wide);
    }
    return s.done(a);
}

/// The compression of GIF. Each code stands for a pixel, or for what an earlier code stood for and one more.
const Codes = struct {
    r: *Io.Reader,
    /// Bits of a pixel.
    start: u4,
    width: u4 = 0,
    next: u16 = 0,
    last: ?u16 = null,
    before: [4096]u16 = undefined,
    ends: [4096]u8 = undefined,
    /// What the last code stood for, from its end.
    found: [4096]u8 = undefined,
    found_len: usize = 0,
    bits: u32 = 0,
    bits_len: u5 = 0,
    block: u8 = 0,

    fn reset(z: *Codes) void {
        z.width = z.start + 1;
        z.next = (@as(u16, 1) << z.start) + 2;
        z.last = null;
    }

    fn code(z: *Codes) Error!u16 {
        while (z.bits_len < z.width) {
            if (z.block == 0) {
                z.block = try z.r.takeByte();
                if (z.block == 0) return error.BadImage;
            }
            z.bits |= @as(u32, try z.r.takeByte()) << z.bits_len;
            z.bits_len += 8;
            z.block -= 1;
        }
        defer {
            z.bits >>= z.width;
            z.bits_len -= z.width;
        }
        return @intCast(z.bits & ((@as(u32, 1) << z.width) - 1));
    }

    fn read(z: *Codes, out: []u8) Error!void {
        const clear = @as(u16, 1) << z.start;
        var n: usize = 0;
        while (n < out.len) {
            while (z.found_len > 0 and n < out.len) : (n += 1) {
                z.found_len -= 1;
                out[n] = z.found[z.found_len];
            }
            if (n == out.len) return;
            const x = try z.code();
            if (x == clear) {
                z.reset();
                continue;
            }
            if (x == clear + 1) return error.BadImage; // it ends too soon
            const last = z.last orelse {
                if (x > clear) return error.BadImage;
                z.found[0], z.found_len, z.last = .{ @intCast(x), 1, x };
                continue;
            };
            if (x > z.next or (x == z.next and z.next == 4096)) return error.BadImage;
            // A code that is only just being made stands for the last one and its own first pixel.
            var at = x;
            if (x == z.next) {
                at = last;
                z.found_len = 1;
            }
            while (at > clear) : (at = z.before[at]) {
                z.found[z.found_len] = z.ends[at];
                z.found_len += 1;
            }
            const first: u8 = @intCast(at);
            z.found[z.found_len] = first;
            z.found_len += 1;
            if (x == z.next) z.found[0] = first;
            if (z.next < 4096) {
                z.before[z.next], z.ends[z.next] = .{ last, first };
                z.next += 1;
                if (z.next == @as(u16, 1) << z.width and z.width < 12) z.width += 1;
            }
            z.last = x;
        }
    }
};

test "the size of a small version" {
    const t = std.testing;
    try t.expectEqual([2]usize{ 480, 360 }, fit(800, 600));
    try t.expectEqual([2]usize{ 320, 480 }, fit(600, 900));
    try t.expectEqual([2]usize{ 40, 30 }, fit(40, 30));
    try t.expectEqual([2]usize{ 480, 1 }, fit(4000, 2));
}

test quick {
    const t = std.testing;
    const png_start = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR";
    try t.expect(quick(.png, png_start ++ "\x00\x00\x04\x00\x00\x00\x04\x00"));
    try t.expect(!quick(.png, png_start ++ "\x00\x00\x10\x00\x00\x00\x10\x00"));
    try t.expect(!quick(.png, png_start ++ "\xff\xff\xff\xff\xff\xff\xff\xff"));
    try t.expect(!quick(.gif, "GIF89a\x00\x10\x00\x10"));
    const photo = "\xff\xd8\xff\xe0\x00\x04ab\xff\xc0\x00\x11\x08";
    try t.expect(quick(.jpeg, photo ++ "\x02\x00\x02\x00\x03"));
    try t.expect(!quick(.jpeg, photo ++ "\x10\x00\x10\x00\x03"));
}

test "broken images" {
    const t = std.testing;
    var random: std.Random.DefaultPrng = .init(1);
    var b: [600]u8 = undefined;
    for (0..2000) |i| {
        random.fill(&b);
        const kind: Kind = @fromBackingInt(@as(@typeInfo(Kind).@"enum".tag_type, @intCast(i % 4)));
        const head: []const u8 = switch (kind) {
            .jpeg => "\xff\xd8\xff\xc0\x00\x11\x08\x00\x40\x00\x40\x03\x01\x22\x00\x02\x11\x01\x03\x11\x01",
            .png => "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x20\x00\x00\x00\x20\x08\x06\x00\x00\x01",
            .gif => "GIF89a\x20\x00\x20\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff\x2c\x00\x00\x00\x00\x20\x00\x20\x00\x00\x02",
            .webp => "RIFF\x50\x02\x00\x00WEBPVP8L\x44\x02\x00\x00\x2f\x1f\xc0\x07\x00",
        };
        @memcpy(b[0..head.len], head);
        _ = quick(kind, &b);
        if (shrink(t.allocator, t.allocator, kind, &b, i % 8 < 4)) |x| t.allocator.free(x);
    }
}

test "PNGs are turned like in a browser" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chunk = struct {
        fn f(to: Allocator, name: *const [4]u8, data: []const u8) ![]const u8 {
            var length: [4]u8 = undefined;
            std.mem.writeInt(u32, &length, @intCast(data.len), .big);
            // The checksum isn't looked at.
            return std.mem.concat(to, u8, &.{ &length, name, data, "\x00\x00\x00\x00" });
        }
    }.f;
    // Three gray pixels in two rows, of which the one at the top left is black.
    const rows = "\x00\x00\xff\xff\x00\xff\xff\xff";
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Adler32.hash(rows), .big);
    const pixels = try chunk(a, "IDAT", try std.mem.concat(a, u8, &.{ "\x78\x01\x01\x08\x00\xf7\xff", rows, &sum }));
    const head = try chunk(a, "IHDR", "\x00\x00\x00\x03\x00\x00\x00\x02\x08\x00\x00\x00\x00");
    // Where the black one goes, by direction.
    for ([_][2]usize{ .{ 0, 0 }, .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 }, .{ 0, 0 }, .{ 1, 0 }, .{ 1, 2 }, .{ 0, 2 }, .{ 0, 0 } }, 0..) |black, way| {
        const exif = try std.mem.concat(a, u8, &.{ "MM\x00*\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00", &.{@intCast(way)}, "\x00\x00\x00\x00\x00\x00" });
        const small = try png(a, try std.mem.concat(a, u8, &.{ "\x89PNG\r\n\x1a\n", head, try chunk(a, "eXIf", exif), pixels }));
        const on_its_side = way >= 5 and way <= 8;
        try t.expectEqual([2]usize{ if (on_its_side) 2 else 3, if (on_its_side) 3 else 2 }, [2]usize{ small.width, small.height });
        for (0..6) |i| try t.expectEqual(@as(u8, if (i == black[1] * small.width + black[0]) 0 else 255), small.pixels[i * 3]);
    }
}

test "wide and high images" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    // Only the size decides, because nothing follows that could be read.
    for ([_]struct { u32, u32, anyerror }{
        .{ most_side + 1, 1, error.BadImage },
        .{ 1, most_side + 1, error.BadImage },
        .{ most_side, 1, error.ReadFailed },
        .{ 1, most_side, error.ReadFailed },
    }) |x| {
        var b = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x00\x00\x00\x00\x00\x10\x06\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00IDAT\x00\x00\x00\x00".*;
        std.mem.writeInt(u32, b[16..20], x[0], .big);
        std.mem.writeInt(u32, b[20..24], x[1], .big);
        try t.expectError(x[2], png(arena.allocator(), &b));
    }
}

test {
    _ = @import("fuzz.zig");
}
