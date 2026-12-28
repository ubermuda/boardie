//! Writes a zip to somebody who can't be asked to go back, so the size of each file and its checksum come after
//! it. Large ones, and many, are written as in newer versions of the format.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;
const m = @import("model.zig");

pub const How = enum(u16) { store = 0, deflate = 8 };

/// Sizes from here on don't fit in the fields of the first versions.
const large = 0xffff_ffff;
/// The names are in UTF-8, and the sizes come after the file.
const flags = 0x0808;

const File = struct {
    name: []const u8,
    how: How,
    /// In seconds.
    changed: u32,
    time: [2]u16,
    at: u64,
    sum: u32 = 0,
    size: u64 = 0,
    packed_size: u64 = 0,

    fn isLarge(f: File) bool {
        return f.size >= large or f.packed_size >= large;
    }

    fn version(f: File) u16 {
        return if (f.isLarge() or f.at >= large) 45 else 20;
    }
};

pub const Writer = struct {
    gpa: Allocator,
    out: Counted,
    /// Holds the names.
    names: std.heap.ArenaAllocator,
    files: std.ArrayList(File) = .empty,
    sum: std.hash.Crc32 = undefined,
    began: u64 = 0,
    /// Too much for the stack.
    small: *Small,

    const Small = struct { state: flate.Compress, window: [flate.max_window_len]u8, room: [4 << 10]u8 };

    /// Counts what goes through it.
    const Counted = struct {
        to: *Io.Writer,
        n: u64 = 0,
        writer: Io.Writer,

        fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
            const c: *Counted = @alignCast(@fieldParentPtr("writer", w));
            try c.all(w.buffered());
            w.end = 0;
            for (data[0 .. data.len - 1]) |x| try c.all(x);
            for (0..splat) |_| try c.all(data[data.len - 1]);
            return Io.Writer.countSplat(data, splat);
        }

        fn all(c: *Counted, bytes: []const u8) Io.Writer.Error!void {
            try c.to.writeAll(bytes);
            c.n += bytes.len;
        }
    };

    /// It can't be moved once something was written.
    pub fn init(gpa: Allocator, out: *Io.Writer) Allocator.Error!Writer {
        const small = try gpa.create(Small);
        return .{ .gpa = gpa, .names = .init(gpa), .small = small, .out = .{ .to = out, .writer = .{ .vtable = &.{ .drain = Counted.drain }, .buffer = &small.room } } };
    }

    pub fn deinit(z: *Writer) void {
        z.gpa.destroy(z.small);
        z.files.deinit(z.gpa);
        z.names.deinit();
    }

    fn at(z: *const Writer) u64 {
        return z.out.n + z.out.writer.end;
    }

    /// Starts a file. What follows until end is in it.
    pub fn begin(z: *Writer, name: []const u8, how: How, changed: m.Time) !void {
        const f: File = .{ .name = try z.names.allocator().dupe(u8, name), .how = how, .changed = @truncate(@as(u64, @intCast(@max(0, @divFloor(changed.us, 1_000_000))))), .time = dos(changed), .at = z.at() };
        try z.files.append(z.gpa, f);
        const w = &z.out.writer;
        try numbers(w, .{ @as(u32, 0x04034b50), @as(u16, 20), @as(u16, flags), @backingInt(how), f.time[0], f.time[1], @as(u32, 0), @as(u32, 0), @as(u32, 0), try length(name), @as(u16, 9) });
        try w.writeAll(name);
        try writeTime(w, f);
        z.sum = .init();
        z.began = z.at();
        if (how == .deflate) try z.start();
    }

    /// Not inlined, because it takes much of the stack.
    noinline fn start(z: *Writer) Io.Writer.Error!void {
        z.small.state = try .init(&z.out.writer, &z.small.window, .raw, .level_4);
    }

    pub fn put(z: *Writer, bytes: []const u8) Io.Writer.Error!void {
        const f = &z.files.items[z.files.items.len - 1];
        z.sum.update(bytes);
        f.size += bytes.len;
        try if (f.how == .deflate) z.small.state.writer.writeAll(bytes) else z.out.writer.writeAll(bytes);
    }

    pub fn end(z: *Writer) Io.Writer.Error!void {
        const f = &z.files.items[z.files.items.len - 1];
        if (f.how == .deflate) try z.small.state.finish();
        f.packed_size = z.at() - z.began;
        f.sum = z.sum.final();
        const w = &z.out.writer;
        try numbers(w, .{ @as(u32, 0x08074b50), f.sum });
        if (f.isLarge()) try numbers(w, .{ f.packed_size, f.size }) else try numbers(w, .{ @as(u32, @intCast(f.packed_size)), @as(u32, @intCast(f.size)) });
    }

    /// A whole file.
    pub fn add(z: *Writer, name: []const u8, how: How, changed: m.Time, bytes: []const u8) !void {
        try z.begin(name, how, changed);
        try z.put(bytes);
        try z.end();
    }

    /// Writes the list of files. Nothing can follow.
    pub fn finish(z: *Writer) Io.Writer.Error!void {
        const w = &z.out.writer;
        const from = z.at();
        for (z.files.items) |f| {
            const more = f.isLarge() or f.at >= large;
            try numbers(w, .{ @as(u32, 0x02014b50), @as(u16, 3 << 8) | f.version(), f.version(), @as(u16, flags), @backingInt(f.how), f.time[0], f.time[1], f.sum });
            // All three are in the part for large ones, when there is one.
            for ([_]u64{ f.packed_size, f.size }) |n| try numbers(w, .{if (more) @as(u32, large) else @as(u32, @intCast(n))});
            try numbers(w, .{ @as(u16, @intCast(f.name.len)), @as(u16, if (more) 9 + 28 else 9), @as(u16, 0), @as(u16, 0), @as(u16, 0), @as(u32, 0o100644 << 16), if (more) @as(u32, large) else @as(u32, @intCast(f.at)) });
            try w.writeAll(f.name);
            try writeTime(w, f);
            if (more) try numbers(w, .{ @as(u16, 1), @as(u16, 24), f.size, f.packed_size, f.at });
        }
        const to = z.at();
        const n = z.files.items.len;
        const more = n >= 0xffff or to - from >= large or from >= large;
        if (more) try numbers(w, .{ @as(u32, 0x06064b50), @as(u64, 44), @as(u16, 45), @as(u16, 45), @as(u32, 0), @as(u32, 0), @as(u64, n), @as(u64, n), to - from, from, @as(u32, 0x07064b50), @as(u32, 0), to, @as(u32, 1) });
        const count: u16 = if (more) 0xffff else @intCast(n);
        try numbers(w, .{ @as(u32, 0x06054b50), @as(u16, 0), @as(u16, 0), count, count, if (more) @as(u32, large) else @as(u32, @intCast(to - from)), if (more) @as(u32, large) else @as(u32, @intCast(from)), @as(u16, 0) });
        try w.flush();
    }

    fn length(name: []const u8) error{NameTooLong}!u16 {
        return std.math.cast(u16, name.len) orelse error.NameTooLong;
    }

    fn writeTime(w: *Io.Writer, f: File) Io.Writer.Error!void {
        try numbers(w, .{ @as(u16, 0x5455), @as(u16, 5), @as(u8, 1), f.changed });
    }

    fn numbers(w: *Io.Writer, all: anytype) Io.Writer.Error!void {
        inline for (all) |x| try w.writeInt(@TypeOf(x), x, .little);
    }
};

/// The time and the day as MS-DOS had them, which starts in 1980 and counts in steps of two seconds.
fn dos(t: m.Time) [2]u16 {
    var b: [27]u8 = undefined;
    const s = t.text(&b);
    const n = struct {
        fn n(x: []const u8) u16 {
            return std.fmt.parseInt(u16, x, 10) catch unreachable;
        }
    }.n;
    const year = n(s[0..4]);
    if (year < 1980) return .{ 0, 1 << 5 | 1 };
    return .{ n(s[11..13]) << 11 | n(s[14..16]) << 5 | n(s[17..19]) / 2, @as(u16, @min(year - 1980, 127)) << 9 | n(s[5..7]) << 5 | n(s[8..10]) };
}

test Writer {
    const t = std.testing;
    var out: Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var z: Writer = try .init(t.allocator, &out.writer);
    defer z.deinit();
    const at = m.Time.parse("2026-12-28T14:05:06Z").?;
    const row = "All work and no play. ".*;
    const rows: [5000]@TypeOf(row) = @splat(row);
    const long: []const u8 = std.mem.asBytes(&rows);
    try z.add("a é.txt", .deflate, at, long);
    try z.add("b", .store, at, "as it is");
    try z.add("empty", .deflate, at, "");
    try z.finish();
    const bytes = out.written();
    try t.expect(bytes.len < 5000);
    try t.expectEqual([2]u16{ 14 << 11 | 5 << 5 | 3, 46 << 9 | 12 << 5 | 28 }, dos(at));

    // As the standard library reads it.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "x.zip", .data = bytes });
    const f = try tmp.dir.openFile(t.io, "x.zip", .{});
    defer f.close(t.io);
    var room: [1024]u8 = undefined;
    var reader = f.reader(t.io, &room);
    try std.zip.extract(tmp.dir, &reader, .{});
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{ .{ "a é.txt", long }, .{ "b", "as it is" }, .{ "empty", "" } }) |x| try t.expectEqualStrings(x[1], try tmp.dir.readFileAlloc(t.io, x[0], arena.allocator(), .unlimited));
}
