//! Reads a form with a file in it, as browsers send them, without keeping it in memory.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;

pub const Form = struct { id: []const u8 = "", name: []const u8 = "" };

pub const Error = error{ NotAForm, TooLarge, ReadFailed, WriteFailed, OutOfMemory };

/// Reads the whole form. The file goes to what to.start returns, once it comes.
pub fn read(a: Allocator, in: *Io.Reader, content_type: []const u8, to: anytype, most: u64) (Error || @TypeOf(to.*).Error)!Form {
    const boundary = parameter(content_type, "boundary") orelse return error.NotAForm;
    if (boundary.len == 0 or boundary.len > 70) return error.NotAForm;
    const mark = try std.fmt.allocPrint(a, "\r\n--{s}", .{boundary});
    var form: Form = .{};
    var found = false;
    // What comes before the first part means nothing. That part has no new line before it.
    try skipLine(in, mark[2..]);
    var parts: usize = 0;
    while (true) : (parts += 1) {
        var disposition: []const u8 = "";
        var lines: usize = 0;
        if (parts == 20) return error.NotAForm;
        while (true) : (lines += 1) {
            const line = std.mem.trimEnd(u8, in.takeDelimiterInclusive('\n') catch |e| return wrong(e), "\r\n");
            if (line.len == 0) break;
            if (lines == 20) return error.NotAForm;
            const colon = std.mem.findScalar(u8, line, ':') orelse continue;
            if (std.ascii.eqlIgnoreCase(line[0..colon], "content-disposition")) disposition = try a.dupe(u8, line[colon + 1 ..]);
        }
        const name = parameter(disposition, "name") orelse "";
        const called = parameter(disposition, "filename") orelse "";
        if (eql(u8, name, "file") and called.len > 0 and !found) {
            form.name = try unescaped(a, called);
            found = true;
            const w = try to.start();
            pour(in, mark, w, most) catch |e| return wrong(e);
            try w.flush();
        } else {
            // Only the start is kept, because the rest of a form never counts as much as the file.
            var room: [100]u8 = undefined;
            const kept = pourSome(in, mark, &room) catch |e| return wrong(e);
            if (eql(u8, name, "id")) form.id = try a.dupe(u8, kept);
        }
        // Two lines after the last one, and a new line after the others.
        const end = in.takeDelimiterInclusive('\n') catch |e| switch (e) {
            error.EndOfStream => "--",
            else => return wrong(e),
        };
        if (std.mem.startsWith(u8, end, "--")) break;
    }
    _ = in.discardRemaining() catch return error.ReadFailed;
    if (!found) return error.NotAForm;
    return form;
}

fn wrong(e: anyerror) Error {
    return switch (e) {
        error.TooLarge => error.TooLarge,
        error.ReadFailed => error.ReadFailed,
        error.WriteFailed => error.WriteFailed,
        else => error.NotAForm,
    };
}

fn skipLine(in: *Io.Reader, mark: []const u8) Error!void {
    while (true) {
        const line = in.takeDelimiterInclusive('\n') catch |e| return wrong(e);
        if (eql(u8, std.mem.trimEnd(u8, line, " \t\r\n"), mark)) return;
    }
}

/// Reads everything up to a mark, and keeps as much as fits.
fn pourSome(in: *Io.Reader, mark: []const u8, room: []u8) ![]const u8 {
    var pass: [256]u8 = undefined;
    var rest: Io.Writer.Discarding = .init(&pass);
    var kept: Io.Writer.Hashed(Keep) = .initHasher(&rest.writer, .{ .room = room }, &.{});
    try pour(in, mark, &kept.writer, std.math.maxInt(u64));
    return room[0..kept.hasher.n];
}

const Keep = struct {
    room: []u8,
    n: usize = 0,

    pub fn update(k: *Keep, b: []const u8) void {
        const some = @min(b.len, k.room.len - k.n);
        @memcpy(k.room[k.n..][0..some], b[0..some]);
        k.n += some;
    }
};

/// Passes on everything up to a mark.
fn pour(in: *Io.Reader, mark: []const u8, out: *Io.Writer, most: u64) !void {
    var n: u64 = 0;
    while (true) {
        const b = in.buffered();
        const at = std.mem.find(u8, b, mark);
        // The start of a mark can be at the end of what is there.
        const some = at orelse (b.len + 1) -| mark.len;
        n += some;
        if (n > most) return error.TooLarge;
        try out.writeAll(b[0..some]);
        in.toss(some);
        if (at != null) return in.toss(mark.len);
        try in.fillMore();
    }
}

/// A parameter of a header, such as boundary in multipart/form-data; boundary=x.
fn parameter(header: []const u8, name: []const u8) ?[]const u8 {
    var i = std.mem.findScalar(u8, header, ';') orelse return null;
    while (i < header.len) {
        i += 1;
        while (i < header.len and (header[i] == ' ' or header[i] == '\t')) i += 1;
        const eq = std.mem.findScalarPos(u8, header, i, '=') orelse return null;
        const this = header[i..eq];
        var from = eq + 1;
        var to = from;
        if (from < header.len and header[from] == '"') {
            from += 1;
            to = from;
            while (to < header.len and header[to] != '"') to += if (header[to] == '\\' and to + 1 < header.len and (header[to + 1] == '"' or header[to + 1] == '\\')) 2 else 1;
            to = @min(to, header.len);
        } else to = std.mem.findScalarPos(u8, header, from, ';') orelse header.len;
        if (std.ascii.eqlIgnoreCase(this, name)) return header[from..to];
        i = std.mem.findScalarPos(u8, header, to, ';') orelse header.len;
    }
    return null;
}

/// The name of a file, as it was before it went in quotes: programs write \", and browsers %22.
fn unescaped(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 1 < s.len and std.mem.findScalar(u8, "()<>@,;:\\\"/[]?=", s[i + 1]) != null) i += 1;
        try out.append(a, s[i]);
    }
    return out.items;
}

test parameter {
    const t = std.testing;
    try t.expectEqualStrings("x1", parameter("multipart/form-data; boundary=x1", "boundary").?);
    const h = " form-data; name=\"file\"; filename=\"a \\\"b\\\"; name=c.png\"";
    try t.expectEqualStrings("file", parameter(h, "name").?);
    try t.expectEqualStrings("a \\\"b\\\"; name=c.png", parameter(h, "filename").?);
    try t.expectEqual(null, parameter(h, "other"));
}

test pour {
    const t = std.testing;
    var long: Io.Reader = .fixed("abcdefgh\r\n--xy");
    var few: [3]u8 = undefined;
    try t.expectEqualStrings("abc", try pourSome(&long, "\r\n--xy", &few));
    for ([_][2][]const u8{ .{ "abc\r\n--xy", "abc" }, .{ "\r\n--xy", "" }, .{ "a\r\n--xz\r\n-\r\n--xy", "a\r\n--xz\r\n-" } }) |x| {
        var in: Io.Reader = .fixed(x[0]);
        var out: Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        try pour(&in, "\r\n--xy", &out.writer, 100);
        try t.expectEqualStrings(x[1], out.written());
    }
}
