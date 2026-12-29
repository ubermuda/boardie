//! What a text consists of: characters and words, in any script. What it is given can be anything, also text
//! that is broken.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// The length of the space that a text starts with, in any script.
fn space(s: []const u8) usize {
    if (s.len == 0) return 0;
    if (s[0] < 0x80) return @intFromBool(std.ascii.isWhitespace(s[0]));
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 0;
    if (n > s.len) return 0;
    return switch (std.unicode.utf8Decode(s[0..n]) catch return 0) {
        0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => n,
        else => 0,
    };
}

const Words = struct {
    rest: []const u8,

    fn next(w: *Words) ?[]const u8 {
        while (space(w.rest) > 0) w.rest = w.rest[space(w.rest)..];
        if (w.rest.len == 0) return null;
        var i: usize = 0;
        while (i < w.rest.len and space(w.rest[i..]) == 0) i += 1;
        defer w.rest = w.rest[i..];
        return w.rest[0..i];
    }
};

pub fn trim(s: []const u8) []const u8 {
    var w: Words = .{ .rest = s };
    const first = w.next() orelse return "";
    var last = first;
    while (w.next()) |x| last = x;
    return s[@intFromPtr(first.ptr) - @intFromPtr(s.ptr) .. @intFromPtr(last.ptr) + last.len - @intFromPtr(s.ptr)];
}

/// All words with one space in between.
pub fn joined(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var w: Words = .{ .rest = s };
    while (w.next()) |x| {
        if (out.items.len > 0) out.appendAssumeCapacity(' ');
        out.appendSliceAssumeCapacity(x);
    }
    return out.items;
}

extern "c" fn towlower(c: c_uint) c_uint;
extern "c" fn towupper(c: c_uint) c_uint;

fn cased(a: Allocator, s: []const u8, comptime change: fn (c_uint) callconv(.c) c_uint) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len + 4);
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const end = @min(i + n, s.len);
        if (n == 1) {
            try out.append(a, if (change == towlower) std.ascii.toLower(s[i]) else std.ascii.toUpper(s[i]));
        } else if (end < i + n) {
            try out.appendSlice(a, s[i..end]); // half of a character
        } else if (std.unicode.utf8Decode(s[i..end])) |c| {
            var b: [4]u8 = undefined;
            try out.appendSlice(a, b[0 .. std.unicode.utf8Encode(@intCast(change(c)), &b) catch unreachable]);
        } else |_| try out.appendSlice(a, s[i..end]);
        i = end;
    }
    return out.items;
}

pub fn lower(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return cased(a, s, towlower);
}
pub fn upper(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return cased(a, s, towupper);
}

/// Keeps names readable inside a history line.
pub fn short(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (nth(s, 80) == null) return s;
    return std.mem.concat(a, u8, &.{ s[0..nth(s, 79).?], "…" });
}

/// At most so many characters.
pub fn atMost(s: []const u8, n: usize) []const u8 {
    return s[0 .. nth(s, n) orelse s.len];
}

/// Where a character starts, or null when the text has no more than that many.
pub fn nth(s: []const u8, n: usize) ?usize {
    var seen: usize = 0;
    for (s, 0..) |c, i| {
        if (c & 0xc0 == 0x80) continue;
        if (seen == n) return i;
        seen += 1;
    }
    return null;
}

/// Whether PostgreSQL can keep it in a text.
pub fn savable(s: []const u8) bool {
    return std.unicode.utf8ValidateSlice(s) and std.mem.findScalar(u8, s, 0) == null;
}

test "half of a character" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "a\xe2", "a\xe2\x80", "\xf0\x9f\x90", "\xc3", "\x80a", "\xff" }) |s| {
        try std.testing.expectEqualStrings(s, try lower(arena.allocator(), s));
        _ = trim(s);
    }
}

test {
    _ = @import("fuzz.zig");
}
