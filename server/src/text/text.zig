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

/// Whether a text has a word that is in small letters already. Almost all texts are read only once, and not copied.
pub fn has(a: Allocator, s: []const u8, word: []const u8) Allocator.Error!bool {
    if (word.len == 0) return true;
    const plain = for (word) |c| {
        if (c >= 0x80) break false;
    } else true;
    if (plain) {
        if (hasPlain(s, word)) return true;
        // Only these two have a small letter that is in ASCII.
        const odd = std.mem.findAny(u8, word, "ik") != null and !isPlain(s) and (std.mem.find(u8, s, "\u{130}") != null or std.mem.find(u8, s, "\u{212a}") != null);
        if (!odd) return false;
    } else if (isPlain(s)) return false;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    return std.mem.find(u8, try lower(arena.allocator(), s), word) != null;
}

const Block = @Vector(32, u8);

fn isPlain(s: []const u8) bool {
    var i: usize = 0;
    while (i + 32 <= s.len) : (i += 32) if (@reduce(.Or, @as(Block, s[i..][0..32].*)) >= 0x80) return false;
    for (s[i..]) |c| if (c >= 0x80) return false;
    return true;
}

/// Looks at 32 places at once for the first and the last letter, large or small, and then at what is between them.
fn hasPlain(s: []const u8, word: []const u8) bool {
    if (word.len > s.len) return false;
    const first = [2]Block{ @splat(word[0]), @splat(std.ascii.toUpper(word[0])) };
    const end = word.len - 1;
    const last = [2]Block{ @splat(word[end]), @splat(std.ascii.toUpper(word[end])) };
    var i: usize = 0;
    while (i + end + 32 <= s.len) : (i += 32) {
        const x: Block = s[i..][0..32].*;
        const y: Block = s[i + end ..][0..32].*;
        var at: u32 = (bits(x == first[0]) | bits(x == first[1])) & (bits(y == last[0]) | bits(y == last[1]));
        while (at != 0) : (at &= at - 1) if (std.ascii.eqlIgnoreCase(s[i + @ctz(at) ..][0..word.len], word)) return true;
    }
    while (i + word.len <= s.len) : (i += 1) if (std.ascii.eqlIgnoreCase(s[i..][0..word.len], word)) return true;
    return false;
}

fn bits(v: @Vector(32, bool)) u32 {
    return @bitCast(v);
}

test has {
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const letters = "abAB k\n";
    var buffer: [200]u8 = undefined;
    for (0..20_000) |_| {
        const s = buffer[0..r.uintLessThan(usize, buffer.len)];
        for (s) |*c| c.* = letters[r.uintLessThan(usize, letters.len)];
        if (s.len > 3 and r.boolean()) s[s.len / 2 ..][0..2].* = "\u{130}".*;
        var word: [6]u8 = undefined;
        const w = word[0..r.intRangeAtMost(usize, 1, 6)];
        for (w) |*c| c.* = "abki"[r.uintLessThan(usize, 4)];
        _ = arena.reset(.retain_capacity);
        const small = try lower(arena.allocator(), s);
        try std.testing.expectEqual(std.mem.find(u8, small, w) != null, try has(std.testing.allocator, s, w));
    }
    try std.testing.expect(!try has(std.testing.allocator, "cafe", "\u{e9}"));
    try std.testing.expect(try has(std.testing.allocator, "caf\u{e9}", "\u{e9}"));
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
