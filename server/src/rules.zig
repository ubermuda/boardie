//! Checks on text, short codes, excerpts, and places in a list.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const model = @import("model.zig");
const lanes = @import("lanes.zig");

pub const max_name = 200;
pub const max_title = 500;
pub const max_item = 1000;
pub const max_comment = 50_000;
pub const max_description = 200_000;
pub const max_card_limit = 9999;
pub const max_due_soon = 60;
pub const max_url = 2000;
/// On one card.
pub const max_links = 100;

pub const too_busy = "The server is busy. Wait a moment and try again.";

/// One request: where its memory comes from, and what went wrong with it.
pub const Request = struct {
    io: Io,
    a: Allocator,
    status: u16 = 500,
    message: []const u8 = "",
    /// Set when a body or query doesn't fit.
    wrong: ?[]const u8 = null,
    /// More headers for the answer, such as cookies.
    headers: std.ArrayList(std.http.Header) = .empty,
    /// Whether it may go well later, when others are done.
    later: bool = false,
    /// Whether something was saved, so that it can't start again.
    saved: bool = false,
    /// Whether it did start again, so that it isn't counted twice.
    again: bool = false,
    /// The last event that came of it.
    seq: i64 = 0,
    /// Who signed in here before, or still is.
    familiar: []const u8 = "",
    /// What it has of the share of whoever sent it.
    part: ?*lanes.Part = null,
    /// The browser it comes from: what its session goes by, which nobody else gets to see, and what
    /// it says it is. Requests with a key have none.
    browser: struct {
        key: []const u8 = "",
        agent: []const u8 = "",
        /// Who it was when the request came in, and the round their sessions were in.
        person: []const u8 = "",
        round: i64 = 0,
    } = .{},

    pub const Error = error{ Known, OutOfMemory };

    /// Ends the request with a message that is safe to show.
    pub fn fail(r: *Request, status: u16, comptime format: []const u8, args: anytype) Error {
        r.status = status;
        const message = try std.fmt.allocPrint(r.a, format, args);
        // It can quote what was sent, and that can be anything.
        r.message = if (std.unicode.utf8ValidateSlice(message)) message else try std.fmt.allocPrint(r.a, "{f}", .{std.unicode.fmtUtf8(message)});
        return error.Known;
    }

    /// Ends the request because too many wait for the same. It can start again a little later.
    pub fn busy(r: *Request) Error {
        r.later = true;
        try r.header("retry-after", "5");
        return r.fail(503, too_busy, .{});
    }

    /// Takes a place among what somebody has under way, or ends the request, which can start again later.
    pub fn enter(r: *Request, what: lanes.What, comptime full: []const u8) Error!void {
        const p = r.part orelse return;
        if (p.take(what, 1)) return;
        r.later = true;
        try r.header("retry-after", "5");
        return r.fail(503, full, .{});
    }

    /// Ends the request because of the server, and logs why.
    pub fn internal(r: *Request, comptime format: []const u8, args: anytype) Error {
        r.status = 500;
        std.log.err("a request failed: " ++ format, args);
        r.message = "Something went wrong on the server. Try again.";
        return error.Known;
    }

    /// A body or query that doesn't fit, with what is wrong.
    pub fn unfit(r: *Request, status: u16, what: []const u8) Error {
        r.status = status;
        r.message = "validation failed";
        r.wrong = what;
        return error.Known;
    }

    /// Sets a header of the answer, instead of an earlier one with that name.
    pub fn header(r: *Request, name: []const u8, value: []const u8) Allocator.Error!void {
        for (r.headers.items) |*h| if (std.mem.eql(u8, h.name, name)) {
            h.value = value;
            return;
        };
        try r.headers.append(r.a, .{ .name = name, .value = value });
    }

    pub fn print(r: *Request, comptime format: []const u8, args: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(r.a, format, args);
    }

    /// Cleans up text that must be a single, non-empty line.
    pub fn line(r: *Request, comptime what: []const u8, s: []const u8, max: usize) Error![]const u8 {
        const out = try joined(r.a, s);
        if (out.len == 0) return r.fail(422, what ++ " can’t be empty.", .{});
        try r.length(what, out, max);
        return out;
    }

    pub fn length(r: *Request, comptime what: []const u8, s: []const u8, max: usize) Error!void {
        const n = std.unicode.utf8CountCodepoints(s) catch return r.fail(422, what ++ " contains characters that can’t be saved.", .{});
        if (n > max) return r.fail(422, what ++ " can’t be longer than {d} characters.", .{max});
        if (std.mem.findScalar(u8, s, 0) != null) return r.fail(422, what ++ " contains characters that can’t be saved.", .{});
    }

    pub fn comment(r: *Request, s: []const u8) Error![]const u8 {
        const out = trim(s);
        if (out.len == 0) return r.fail(422, "The comment can’t be empty.", .{});
        try r.length("The comment", out, max_comment);
        return out;
    }

    /// The ID a client chose, or a new one.
    pub fn orNew(r: *Request, chosen: ?[]const u8) Error![]const u8 {
        const s = chosen orelse "";
        if (s.len == 0) return r.newId();
        return try parseId(r.a, s) orelse r.fail(422, "\"{s}\" is not a valid ID.", .{s});
    }

    pub fn now(r: *Request) model.Time {
        return .{ .us = Io.Clock.real.now(r.io).toMicroseconds() };
    }

    /// Time ordered, also within one millisecond.
    pub fn newId(r: *Request) Allocator.Error![]const u8 {
        const us: u64 = @intCast(r.now().us);
        // 48 bits of milliseconds and 12 for the part of one that has passed.
        var at = (us / 1000) << 12 | (us % 1000) * 4096 / 1000;
        var last = last_id.load(.monotonic);
        while (true) {
            at = @max(at, last + 1);
            last = last_id.cmpxchgWeak(last, at, .monotonic, .monotonic) orelse break;
        }
        var b: [16]u8 = undefined;
        r.io.random(b[8..]);
        std.mem.writeInt(u48, b[0..6], @intCast(at >> 12), .big);
        std.mem.writeInt(u16, b[6..8], 0x7000 | @as(u16, @intCast(at & 0xfff)), .big);
        b[8] = b[8] & 0x3f | 0x80;
        return hyphens(r.a, b);
    }
};

var last_id: std.atomic.Value(u64) = .init(0);

pub fn hyphens(a: Allocator, b: [16]u8) Allocator.Error![]const u8 {
    const h = std.fmt.bytesToHex(b, .lower);
    return std.mem.concat(a, u8, &.{ h[0..8], "-", h[8..12], "-", h[12..16], "-", h[16..20], "-", h[20..] });
}

/// An ID in the way it is saved. Anything else stays as it is.
pub fn clean(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return try parseId(a, s) orelse s;
}

/// An ID in the way it is saved, or null for anything else.
/// It can also be written the other ways that Go reads: after urn:uuid:, between braces, and without hyphens.
pub fn parseId(a: Allocator, given: []const u8) Allocator.Error!?[]const u8 {
    const s = switch (given.len) {
        36 => given,
        38 => given[1..37],
        45 => if (std.ascii.eqlIgnoreCase(given[0..9], "urn:uuid:")) given[9..] else return null,
        32 => try std.fmt.allocPrint(a, "{s}-{s}-{s}-{s}-{s}", .{ given[0..8], given[8..12], given[12..16], given[16..20], given[20..] }),
        else => return null,
    };
    const out = try a.alloc(u8, 36);
    for (s, out, 0..) |c, *o, i| {
        const fits = switch (i) {
            8, 13, 18, 23 => c == '-',
            else => std.ascii.isHex(c),
        };
        if (!fits) return null;
        o.* = std.ascii.toLower(c);
    }
    return out;
}

// Text

pub const trim = @import("text").trim;
pub const joined = @import("text").joined;
pub const lower = @import("text").lower;
pub const has = @import("text").has;
pub const upper = @import("text").upper;
pub const short = @import("text").short;
pub const atMost = @import("text").atMost;
pub const nth = @import("text").nth;
pub const savable = @import("text").savable;

/// The JSON of a value. What isn't there is left out.
pub fn json(a: Allocator, v: anytype) Allocator.Error![]const u8 {
    const Whole = struct {
        fn write(x: @TypeOf(v), w: *Io.Writer) Io.Writer.Error!void {
            return std.json.Stringify.value(x, .{ .emit_null_optional_fields = false }, w);
        }
    };
    return written(a, v, Whole.write);
}

/// What a function writes. Something large is only counted from there on and then written again, because
/// text that grows needs up to three times the memory.
pub fn written(a: Allocator, v: anytype, comptime write: anytype) Allocator.Error![]const u8 {
    // Without this, each comma and quote would go through a call that isn't inlined.
    var room: [4096]u8 = undefined;
    var beginning: Beginning = .{ .kept = .init(a), .writer = .{ .vtable = &.{ .drain = Beginning.drain }, .buffer = &room } };
    defer beginning.kept.deinit();
    beginning.all(v, write) catch return error.OutOfMemory;
    if (beginning.size <= Beginning.most) return beginning.kept.toOwnedSlice();
    const whole = try a.alloc(u8, beginning.size);
    var w: Io.Writer = .fixed(whole);
    write(v, &w) catch return error.OutOfMemory;
    return w.buffered();
}

/// Keeps what is written, or only counts it once it is more than this.
const Beginning = struct {
    const most = 1 << 20;

    kept: Io.Writer.Allocating,
    size: usize = 0,
    writer: Io.Writer,

    fn all(b: *Beginning, v: anytype, comptime write: anytype) Io.Writer.Error!void {
        try write(v, &b.writer);
        try b.writer.flush();
    }

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const b: *Beginning = @alignCast(@fieldParentPtr("writer", w));
        const n = Io.Writer.countSplat(data, splat);
        const held = w.buffered();
        const was = b.size;
        b.size += held.len + n;
        if (b.size <= most) {
            try b.kept.writer.writeAll(held);
            try b.kept.writer.writeSplatAll(@constCast(data), splat);
        } else if (was <= most) {
            const a = b.kept.allocator;
            b.kept.deinit();
            b.kept = .init(a);
        }
        w.end = 0;
        return n;
    }
};

test json {
    const t = std.testing;
    for ([_]usize{ 0, 10, 300_000, 524_281, 524_282, 700_000 }) |n| {
        const text = try t.allocator.alloc(u8, n);
        defer t.allocator.free(text);
        @memset(text, '\n');
        const got = try json(t.allocator, .{ .a = @as([]const u8, text), .b = 1 });
        defer t.allocator.free(got);
        try t.expectEqual(n * 2 + 14, got.len);
        try t.expect(std.mem.endsWith(u8, got, "\",\"b\":1}"));
    }
}

/// Whether some JSON has so much in it, or so deep, that reading it would take far more memory than it is
/// long. What isn't JSON is left to whoever reads it.
pub fn tangled(a: Allocator, text: []const u8) Allocator.Error!bool {
    var s: std.json.Scanner = .initCompleteInput(a, text);
    defer s.deinit();
    var n: usize = 0;
    while (true) switch (s.next() catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else false) {
        .end_of_document => return false,
        .array_end, .object_end => {},
        // Pieces of one text or number, such as before each new line.
        .partial_number, .partial_string, .partial_string_escaped_1, .partial_string_escaped_2, .partial_string_escaped_3, .partial_string_escaped_4 => {},
        else => {
            n += 1;
            if (n > 50_000 or s.stackHeight() > 100) return true;
        },
    };
}

/// Whether every value is of the kind that T has there. The standard library also takes a list of numbers for
/// a text, and a text for a number, which whoever looks at a request on its way wouldn't expect. What isn't
/// JSON, and what T doesn't have, is left to whoever reads it.
pub fn fitting(comptime T: type, a: Allocator, text: []const u8) Allocator.Error!bool {
    var s: std.json.Scanner = .initCompleteInput(a, text);
    defer s.deinit();
    return fitsNext(T, a, &s) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else true;
}

fn fitsNext(comptime T: type, a: Allocator, s: *std.json.Scanner) !bool {
    const kind = try s.peekNextTokenType();
    if (T == std.json.Value or kind == .null) {
        try s.skipValue();
        return true;
    }
    const want: std.json.TokenType = switch (@typeInfo(T)) {
        .optional => |o| return fitsNext(o.child, a, s),
        .bool => if (kind == .false) .false else .true,
        .int, .float => .number,
        .@"enum" => {
            if (kind != .string) return false;
            const name = switch (try s.nextAlloc(a, .alloc_if_needed)) {
                .string, .allocated_string => |x| x,
                else => return true,
            };
            return std.meta.stringToEnum(T, name) != null;
        },
        .pointer => |p| if (p.child == u8) .string else {
            if (kind != .array_begin) return false;
            _ = try s.next();
            while (try s.peekNextTokenType() != .array_end) if (!try fitsNext(p.child, a, s)) return false;
            _ = try s.next();
            return true;
        },
        .@"struct" => |t| {
            if (@hasDecl(T, "jsonParse")) {
                try s.skipValue();
                return true;
            }
            if (kind != .object_begin) return false;
            _ = try s.next();
            while (try s.peekNextTokenType() != .object_end) {
                const name = switch (try s.nextAlloc(a, .alloc_if_needed)) {
                    .string, .allocated_string => |x| x,
                    else => return true,
                };
                inline for (t.field_names, t.field_types) |f, F| {
                    if (eql(u8, f, name)) {
                        if (!try fitsNext(F, a, s)) return false;
                        break;
                    }
                } else try s.skipValue();
            }
            _ = try s.next();
            return true;
        },
        else => comptime unreachable,
    };
    if (kind != want) return false;
    try s.skipValue();
    return true;
}

test fitting {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const Color = enum { red, blue };
    const T = struct { title: []const u8, on: ?bool = null, n: i64 = 0, color: ?Color = null, all: []const []const u8 = &.{}, more: ?struct { text: []const u8 } = null };
    for ([_][]const u8{
        "{\"title\":\"a\\n\",\"on\":false,\"n\":3,\"color\":\"red\",\"all\":[\"b\",\"c\"],\"more\":{\"text\":\"d\"},\"other\":[1]}",
        "{\"title\":null,\"on\":null,\"all\":[]}",
        "{\"title\":",
        "nonsense",
    }) |x| try t.expect(try fitting(T, arena.allocator(), x));
    for ([_][]const u8{
        "{\"title\":[104,116]}",
        "{\"title\":[]}",
        "{\"title\":1}",
        "{\"n\":\"1\"}",
        "{\"on\":\"true\"}",
        "{\"color\":\"1\"}",
        "{\"color\":1}",
        "{\"all\":[\"a\",[98]]}",
        "{\"all\":\"a\"}",
        "{\"more\":{\"text\":[100]}}",
        "{\"\\u0074itle\":[104]}",
        "[]",
    }) |x| try t.expect(!try fitting(T, arena.allocator(), x));
}

/// JSON can write half of a character that takes two escapes, such as \\ud83d when a text was cut in an
/// emoji. That becomes the sign for a character that isn't known, as in Go.
pub fn mended(a: Allocator, given: []const u8) Allocator.Error![]const u8 {
    const json_text = try readable(a, given);
    if (std.mem.find(u8, json_text, "\\ud") == null and std.mem.find(u8, json_text, "\\uD") == null) return json_text;
    const out = try a.dupe(u8, json_text);
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, out, i, '\\')) |at| {
        const one = half(out[at..]) orelse {
            i = @min(at + 2, out.len);
            continue;
        };
        i = at + 6;
        if (one < 0xdc00) if (half(out[i..])) |two| if (two >= 0xdc00) {
            i += 6;
            continue;
        };
        @memcpy(out[at + 2 ..][0..4], "fffd");
    }
    return out;
}

/// Text with a \u{fffd} for every byte that isn't UTF-8.
fn readable(a: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.unicode.utf8ValidateSlice(text)) return text;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        if (n > 0 and i + n <= text.len and std.unicode.utf8ValidateSlice(text[i..][0..n])) {
            try out.appendSlice(a, text[i..][0..n]);
            i += n;
        } else {
            try out.appendSlice(a, "\u{fffd}");
            i += 1;
        }
    }
    return out.items;
}

/// The half of a character that a text starts with, as an escape.
fn half(s: []const u8) ?u16 {
    if (s.len < 6 or s[0] != '\\' or s[1] != 'u') return null;
    for (s[2..6]) |c| if (!std.ascii.isHex(c)) return null;
    const n = std.fmt.parseInt(u16, s[2..6], 16) catch return null;
    return if (n >= 0xd800 and n <= 0xdfff) n else null;
}

test mended {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{
        .{ "\"a\\ud83d\\udc26\"", "\"a\\ud83d\\udc26\"" }, .{ "\"\\ud83d\"", "\"\\ufffd\"" },               .{ "\"\\uDC26\\uD83Da\"", "\"\\ufffd\\ufffda\"" },
        .{ "\"\\\\ud83d\"", "\"\\\\ud83d\"" },             .{ "\"\\ud83d\\u0041\"", "\"\\ufffd\\u0041\"" }, .{ "\"\\ud83", "\"\\ud83" },
        .{ "\"\\ud83d\\", "\"\\ufffd\\" },
    }) |x| try std.testing.expectEqualStrings(x[1], try mended(arena.allocator(), x[0]));
}

test "half of a character" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "a\xe2", "a\xe2\x80", "\xf0\x9f\x90", "\xc3", "\x80a", "\xff" }) |s| {
        _ = try freeCode(arena.allocator(), s, &.{});
        _ = try excerpt(arena.allocator(), s, max_excerpt);
    }
}

test tangled {
    const t = std.testing;
    try t.expect(!try tangled(t.allocator, "{\"a\":[1,2,{\"b\":null}]}"));
    try t.expect(!try tangled(t.allocator, "[1,"));
    try t.expect(!try tangled(t.allocator, ""));
    var lines: [120_002]u8 = @splat('\\');
    for (1..60_001) |i| lines[i * 2] = 'n';
    lines[0], lines[lines.len - 1] = .{ '"', '"' };
    try t.expect(!try tangled(t.allocator, &lines));
    const deep: [101]u8 = @splat('[');
    try t.expect(try tangled(t.allocator, &deep));
    try t.expect(!try tangled(t.allocator, deep[1..]));
    var many: [100_002]u8 = @splat('0');
    many[0] = '[';
    for (1..50_001) |i| many[i * 2] = ',';
    try t.expect(try tangled(t.allocator, &many));
    try t.expect(!try tangled(t.allocator, many[0..99_998]));
}

// Codes

pub fn isBoardCode(s: []const u8) bool {
    if (s.len < 2 or s.len > 10 or !std.ascii.isUpper(s[0])) return false;
    for (s) |c| if (!std.ascii.isUpper(c) and !std.ascii.isDigit(c)) return false;
    return true;
}

const max_code = 10;

/// Whether it is a day that exists, such as 2027-01-15. Not before 1900.
pub fn isDay(s: []const u8) bool {
    if (s.len != 10 or s[4] != '-' or s[7] != '-') return false;
    for (s, 0..) |c, i| if (i != 4 and i != 7 and !std.ascii.isDigit(c)) return false;
    const year = std.fmt.parseInt(u16, s[0..4], 10) catch return false;
    const month = std.fmt.parseInt(u8, s[5..7], 10) catch return false;
    const day = std.fmt.parseInt(u8, s[8..10], 10) catch return false;
    if (year < 1900 or month < 1 or month > 12 or day < 1) return false;
    return day <= std.time.epoch.getDaysInMonth(year, @fromBackingInt(@intCast(month)));
}

/// What the front of a card can show.
const on_front = [_][]const u8{ "description", "checklist", "comments", "attachments", "due" };

/// What the front of a card shows, with one space between, or null unless each thing is there once.
pub fn cardFront(a: Allocator, given: []const u8) Allocator.Error!?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var seen: [on_front.len]bool = @splat(false);
    var it = std.mem.tokenizeScalar(u8, given, ' ');
    while (it.next()) |word| {
        const name = if (word[0] == '-') word[1..] else word;
        const i = for (on_front, 0..) |x, i| {
            if (std.mem.eql(u8, x, name)) break i;
        } else return null;
        if (seen[i]) return null;
        seen[i] = true;
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, word);
    }
    return if (std.mem.allEqual(bool, &seen, true)) out.items else null;
}

test isDay {
    for ([_][]const u8{ "2027-01-15", "2028-02-29", "1900-12-31", "9999-04-30" }) |x| try std.testing.expect(isDay(x));
    for ([_][]const u8{ "", "2027-1-15", "2027-02-29", "2100-02-29", "2027-04-31", "2027-13-01", "2027-00-01", "2027-01-00", "1899-12-31", "2027-01-15 ", "2027/01/15", "+027-01-15", "2027-01-1a" }) |x| try std.testing.expect(!isDay(x));
}

test cardFront {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("due -checklist comments -attachments description", (try cardFront(a, " due  -checklist comments -attachments description ")).?);
    for ([_][]const u8{ "", "due", "description checklist comments attachments", "description checklist comments attachments due due", "description checklist comments attachments --due", "description checklist comments attachments -", "Description checklist comments attachments due" }) |x| {
        try std.testing.expectEqual(null, try cardFront(a, x));
    }
}

/// Suggests a code for a board that isn't among the ones in use.
pub fn freeCode(a: Allocator, name: []const u8, used: []const []const u8) Allocator.Error![]const u8 {
    const code = try codeFor(a, name);
    var c = code;
    var i: usize = 2;
    while (true) : (i += 1) {
        for (used) |u| {
            if (eql(u8, u, c)) break;
        } else return c;
        const n = try std.fmt.allocPrint(a, "{d}", .{i});
        c = try std.mem.concat(a, u8, &.{ code[0..@min(code.len, max_code - n.len)], n });
    }
}

/// The first letter of each word, or all of one short word.
fn codeFor(a: Allocator, name: []const u8) Allocator.Error![]const u8 {
    const big = try upper(a, name);
    var words: std.ArrayList([]const u8) = .empty;
    var word: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i <= big.len) {
        const n = if (i < big.len) std.unicode.utf8ByteSequenceLength(big[i]) catch 1 else 1;
        const c: u21 = if (i + n <= big.len) std.unicode.utf8Decode(big[i..][0..n]) catch ' ' else ' ';
        i += n;
        switch (c) {
            '\'', '’', 0x300...0x36f => continue,
            else => {},
        }
        const plain = withoutAccent(c);
        if (plain != 0) {
            try word.append(a, plain);
        } else if (word.items.len > 0) {
            if (words.items.len > 0 or !std.ascii.isDigit(word.items[0])) try words.append(a, word.items);
            word = .empty;
        }
    }
    const w = words.items;
    var code: std.ArrayList(u8) = .empty;
    if (w.len == 1) {
        try code.appendSlice(a, if (w[0].len <= 7) w[0] else w[0][0..4]);
    } else for (w[0..@min(w.len, 5)]) |x| try code.append(a, x[0]);
    return if (code.items.len < 2) "BOARD" else code.items;
}

/// The letter A to Z or digit that a capital is, or 0. Zig has no tables for accents, so this knows
/// those of Western and Central Europe. A board in another language gets fewer letters in its code
/// than in the Go server, and people can change it.
fn withoutAccent(c: u21) u8 {
    if (c < 0x80) return if (std.ascii.isUpper(@intCast(c)) or std.ascii.isDigit(@intCast(c))) @intCast(c) else 0;
    return switch (c) {
        'À'...'Å', 'Ā', 'Ă', 'Ą' => 'A',
        'Ç', 'Ć', 'Ĉ', 'Ċ', 'Č' => 'C',
        'Ď' => 'D',
        'È'...'Ë', 'Ē', 'Ĕ', 'Ė', 'Ę', 'Ě' => 'E',
        'Ĝ', 'Ğ', 'Ġ', 'Ģ' => 'G',
        'Ĥ' => 'H',
        'Ì'...'Ï', 'Ĩ', 'Ī', 'Ĭ', 'Į', 'İ' => 'I',
        'Ĵ' => 'J',
        'Ķ' => 'K',
        'Ĺ', 'Ļ', 'Ľ' => 'L',
        'Ñ', 'Ń', 'Ņ', 'Ň' => 'N',
        'Ò'...'Ö', 'Ō', 'Ŏ', 'Ő' => 'O',
        'Ŕ', 'Ŗ', 'Ř' => 'R',
        'Ś', 'Ŝ', 'Ş', 'Š', 'Ș' => 'S',
        'Ţ', 'Ť', 'Ț' => 'T',
        'Ù'...'Ü', 'Ũ', 'Ū', 'Ŭ', 'Ů', 'Ű', 'Ų' => 'U',
        'Ŵ' => 'W',
        'Ý', 'Ŷ', 'Ÿ' => 'Y',
        'Ź', 'Ż', 'Ž' => 'Z',
        else => 0,
    };
}

/// The code of the board and the number, for a card code in capitals.
pub fn cardCode(s: []const u8) ?struct { []const u8, i64 } {
    const at = std.mem.findScalar(u8, s, '-') orelse return null;
    const n = s[at + 1 ..];
    if (!isBoardCode(s[0..at]) or n.len < 1 or n.len > 9 or n[0] == '0') return null;
    for (n) |c| if (!std.ascii.isDigit(c)) return null;
    return .{ s[0..at], std.fmt.parseInt(i64, n, 10) catch return null };
}

// Excerpts. Each step does what a regular expression does in the Go server.

pub const max_excerpt = 140;
const max_read = 2000;

fn blank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0c;
}
fn gap(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// How much of a line only marks it as a quote, a title, or an item of a list.
fn lineMark(s: []const u8) usize {
    var i: usize = 0;
    while (i < s.len and gap(s[i])) i += 1;
    while (i < s.len and s[i] == '>') {
        i += 1;
        if (i < s.len and gap(s[i])) i += 1;
    }
    const start = i;
    if (i == s.len) return i;
    if (s[i] == '#') {
        while (i < s.len and s[i] == '#') i += 1;
        if (i - start > 6) return start;
    } else if (s[i] == '-' or s[i] == '*' or s[i] == '+') {
        i += 1;
    } else {
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        if (i == start or i - start > 9 or i == s.len or (s[i] != '.' and s[i] != ')')) return start;
        i += 1;
    }
    const mark = i;
    while (i < s.len and gap(s[i])) i += 1;
    if (i == mark) return start;
    if (s[start] == '-' or s[start] == '*' or s[start] == '+') {
        const r = s[i..];
        if (r.len > 3 and r[0] == '[' and (r[1] == ' ' or r[1] == 'x' or r[1] == 'X') and r[2] == ']' and gap(r[3])) {
            i += 3;
            while (i < s.len and gap(s[i])) i += 1;
        }
    }
    return i;
}

/// A line of only marks: how many, or null.
fn ruleMarks(s: []const u8) ?usize {
    var n: usize = 0;
    for (s) |c| {
        if (c == '-' or c == '*' or c == '_') n += 1 else if (!blank(c)) return null;
    }
    return n;
}

fn linkAt(s: []const u8) ?struct { text: []const u8, len: usize } {
    var i: usize = if (s[0] == '!') 1 else 0;
    if (i >= s.len or s[i] != '[') return null;
    const start = i + 1;
    i = std.mem.findAnyPos(u8, s, start, "]\n") orelse return null;
    const text = s[start..i];
    if (s[i] != ']' or i + 1 >= s.len or s[i + 1] != '(') return null;
    i += 2;
    while (i < s.len and s[i] != ')' and !blank(s[i])) i += 1;
    if (i < s.len and blank(s[i])) {
        while (i < s.len and blank(s[i])) i += 1;
        if (i >= s.len or s[i] != '"') return null;
        i = std.mem.findAnyPos(u8, s, i + 1, "\"\n") orelse return null;
        if (s[i] != '"') return null;
        i += 1;
    }
    if (i >= s.len or s[i] != ')') return null;
    return .{ .text = text, .len = i + 1 };
}

/// The length of a character that can stand before or after text in italics.
fn beside(s: []const u8, comptime chars: []const u8, comptime quote: []const u8) usize {
    if (std.mem.startsWith(u8, s, quote)) return quote.len;
    return @intFromBool(s.len > 0 and (blank(s[0]) or std.mem.findScalar(u8, chars, s[0]) != null));
}

/// Text in italics: what it is, and where the closing mark is.
fn italics(s: []const u8) ?[]const u8 {
    if (s.len < 3 or (s[0] != '*' and s[0] != '_')) return null;
    const end = std.mem.findAnyPos(u8, s, 1, "*_\n") orelse return null;
    if (s[end] == '\n' or end == 1 or blank(s[1]) or blank(s[end - 1])) return null;
    if (end + 1 < s.len and beside(s[end + 1 ..], ").,:;!?\"'", "”") == 0) return null;
    return s[1..end];
}

/// The start of a text on one line, without its Markdown.
pub fn excerpt(a: Allocator, whole: []const u8, most: usize) Allocator.Error![]const u8 {
    var cut = whole.len > max_read;
    var end = @min(whole.len, max_read);
    while (end < whole.len and whole[end] & 0xc0 == 0x80) end -= 1;

    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, whole[0..end], '\n');
    while (it.next()) |l| {
        const t = std.mem.trimStart(u8, l, " \t\r\x0c");
        const fence = std.mem.startsWith(u8, t, "```") or std.mem.startsWith(u8, t, "~~~");
        try lines.append(a, if (fence) "" else l);
    }
    // A rule can be spread over lines.
    var i: usize = 0;
    while (i < lines.items.len) {
        var marks: usize = 0;
        const from = i;
        while (i < lines.items.len) : (i += 1) marks += ruleMarks(lines.items[i]) orelse break;
        if (marks >= 3) @memset(lines.items[from..i], "");
        i += 1;
    }
    var text: std.ArrayList(u8) = try .initCapacity(a, end + 1);
    for (lines.items) |l| {
        text.appendSliceAssumeCapacity(l[lineMark(l)..]);
        text.appendAssumeCapacity('\n');
    }
    _ = text.pop();

    var links: std.ArrayList(u8) = try .initCapacity(a, text.items.len);
    i = 0;
    while (i < text.items.len) {
        if (text.items[i] == '[' or text.items[i] == '!') if (linkAt(text.items[i..])) |l| {
            links.appendSliceAssumeCapacity(l.text);
            i += l.len;
            continue;
        };
        links.appendAssumeCapacity(text.items[i]);
        i += 1;
    }
    var bold: std.ArrayList(u8) = try .initCapacity(a, links.items.len);
    i = 0;
    while (i < links.items.len) {
        const c = links.items[i];
        const twice = i + 1 < links.items.len and links.items[i + 1] == c;
        if (c == '`') {
            i += 1;
        } else if (twice and (c == '*' or c == '_' or c == '~')) {
            i += 2;
        } else {
            bold.appendAssumeCapacity(c);
            i += 1;
        }
    }
    var soft: std.ArrayList(u8) = try .initCapacity(a, bold.items.len);
    const b = bold.items;
    i = 0;
    while (i < b.len) {
        if (i == 0) if (italics(b)) |t| {
            soft.appendSliceAssumeCapacity(t);
            i = t.len + 2;
            const n = beside(b[i..], ").,:;!?\"'", "”");
            soft.appendSliceAssumeCapacity(b[i..][0..n]);
            i += n;
            continue;
        };
        const before = beside(b[i..], "(\"'", "“");
        if (before > 0) if (italics(b[i + before ..])) |t| {
            soft.appendSliceAssumeCapacity(b[i..][0..before]);
            soft.appendSliceAssumeCapacity(t);
            i += before + t.len + 2;
            const n = beside(b[i..], ").,:;!?\"'", "”");
            soft.appendSliceAssumeCapacity(b[i..][0..n]);
            i += n;
            continue;
        };
        soft.appendAssumeCapacity(b[i]);
        i += 1;
    }
    var out = try joined(a, soft.items);
    if (nth(out, most)) |at| {
        out = out[0..at];
        cut = true;
    }
    if (cut and out.len > 0) return std.mem.concat(a, u8, &.{ std.mem.trimEnd(u8, out, " ,.;:"), "…" });
    return out;
}

/// An excerpt that starts shortly before the first of some words, which are in small letters. cut says that the
/// text itself is from the middle of a longer one.
pub fn partWith(a: Allocator, text: []const u8, words: []const []const u8, cut: bool) Allocator.Error![]const u8 {
    const whole = try excerpt(a, text, max_read);
    const small = try lower(a, whole);
    var at: usize = small.len;
    for (words) |w| at = @min(at, std.mem.find(u8, small, w) orelse continue);
    // Only in the address of a link, for example.
    if (at == small.len) at = 0;
    // A small letter can have another length.
    const n = std.unicode.utf8CountCodepoints(small[0..at]) catch 0;
    var start: usize = 0;
    if (n > 30 or cut) {
        const end = nth(whole, n) orelse whole.len;
        start = nth(whole, n -| 24) orelse 0;
        // Whole words, unless one is that long.
        start = if (std.mem.findScalar(u8, whole[start..end], ' ')) |i| start + i + 1 else end;
    }
    const rest = whole[start..];
    const end = nth(rest, max_excerpt) orelse rest.len;
    return std.mem.concat(a, u8, &.{ if (start > 0 or cut) "… " else "", if (end < rest.len) std.mem.trimEnd(u8, rest[0..end], " ,.;:") else rest, if (end < rest.len) "…" else "" });
}

/// An excerpt that starts at the first thing that is new in a text.
pub fn changedPart(a: Allocator, was: []const u8, now: []const u8) Allocator.Error![]const u8 {
    var start = std.mem.findDiff(u8, was, now) orelse return "";
    var end: usize = 0;
    while (end < was.len - start and end < now.len - start and was[was.len - 1 - end] == now[now.len - 1 - end]) end += 1;
    if (trim(now[start .. now.len - end]).len == 0) return "";
    while (start < now.len and (now[start] == '\n' or now[start] == '\r')) start += 1;
    const begin = if (std.mem.findScalarLast(u8, now[0..start], '\n')) |i| i + 1 else 0;
    if (start - begin <= 40) return excerpt(a, now[begin..], max_excerpt);
    while (start > begin and start < now.len and now[start] & 0xc0 == 0x80) start -= 1;
    if (std.mem.findLastAny(u8, now[begin..start], " \t")) |i| start = begin + i + 1;
    return std.mem.concat(a, u8, &.{ "…", try excerpt(a, now[start..], max_excerpt) });
}

// Places in a list: the same as roci.dev/fracdex, for the positions that the app makes.

const digits = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const smallest = "A00000000000000000000000000";

pub const PlaceError = error{ BadPlace, OutOfMemory };

fn digit(c: u8) usize {
    return std.mem.findScalar(u8, digits, c).?;
}

/// The part of a key that counts, before its fraction.
fn wholePart(key: []const u8) PlaceError![]const u8 {
    for (key) |c| if (!std.ascii.isAlphanumeric(c)) return error.BadPlace;
    const len: usize = switch (key[0]) {
        'a'...'z' => |c| c - 'a' + 2,
        'A'...'Z' => |c| 'Z' - c + 2,
        else => return error.BadPlace,
    };
    if (len > key.len or eql(u8, key, smallest) or (key.len > len and key[key.len - 1] == '0')) return error.BadPlace;
    return key[0..len];
}

/// A position that sorts after a and before b. Either may be empty.
pub fn between(m: Allocator, a: []const u8, b: []const u8) PlaceError![]const u8 {
    const ia = if (a.len > 0) try wholePart(a) else "";
    const ib = if (b.len > 0) try wholePart(b) else "";
    const fa = a[ia.len..];
    const fb = b[ib.len..];
    if (a.len > 0 and b.len > 0 and std.mem.order(u8, a, b) != .lt) return error.BadPlace;
    if (a.len == 0) {
        if (b.len == 0) return "a0";
        if (eql(u8, ib, smallest)) return concat(m, ib, try midpoint(m, "", fb));
        if (ib.len < b.len) return ib;
        return try step(m, ib, false) orelse error.BadPlace;
    }
    if (b.len == 0) return try step(m, ia, true) orelse concat(m, ia, try midpoint(m, fa, ""));
    if (eql(u8, ia, ib)) return concat(m, ia, try midpoint(m, fa, fb));
    const i = try step(m, ia, true) orelse return error.BadPlace;
    if (std.mem.order(u8, i, b) == .lt) return i;
    return concat(m, ia, try midpoint(m, fa, ""));
}

fn concat(m: Allocator, a: []const u8, b: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(m, u8, &.{ a, b });
}

fn midpoint(m: Allocator, a: []const u8, b: []const u8) Allocator.Error![]const u8 {
    if (b.len > 0) {
        var i: usize = 0;
        while (i < b.len and b[i] == (if (i < a.len) a[i] else '0')) i += 1;
        if (i > 0) return concat(m, b[0..i], try midpoint(m, if (i < a.len) a[i..] else "", b[i..]));
    }
    const da = if (a.len > 0) digit(a[0]) else 0;
    const db = if (b.len > 0) digit(b[0]) else digits.len;
    if (db - da > 1) {
        const d = (da + db + 1) / 2;
        return digits[d .. d + 1];
    }
    if (b.len > 1) return b[0..1];
    return concat(m, digits[da .. da + 1], try midpoint(m, if (a.len > 1) a[1..] else "", ""));
}

/// The next whole part up or down, or null at the end of the range.
fn step(m: Allocator, x: []const u8, up: bool) Allocator.Error!?[]const u8 {
    const out = try m.alloc(u8, x.len + 1);
    @memcpy(out[0..x.len], x);
    const last: u8 = if (up) 'z' else '0';
    const first: u8 = if (up) '0' else 'z';
    var i = x.len;
    while (i > 1) {
        i -= 1;
        if (x[i] != last) {
            const d = digit(x[i]);
            out[i] = digits[if (up) d + 1 else d - 1];
            return out[0..x.len];
        }
        out[i] = first;
    }
    if (up and x[0] == 'Z') return "a0";
    if (!up and x[0] == 'a') return "Zz";
    if (x[0] == (if (up) @as(u8, 'z') else 'A')) return null;
    out[0] = if (up) x[0] + 1 else x[0] - 1;
    if (if (up) out[0] > 'a' else out[0] < 'Z') {
        out[x.len] = first;
        return out;
    }
    return out[0 .. x.len - 1];
}

test between {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][3][]const u8{ .{ "", "", "a0" }, .{ "a0", "", "a1" }, .{ "", "a0", "Zz" }, .{ "a0", "a1", "a0V" }, .{ "a0V", "a1", "a0l" }, .{ "a0", "a0V", "a0G" }, .{ "az", "", "b00" }, .{ "", "b00", "az" }, .{ "Zz", "a0", "ZzV" }, .{ "a1", "a2", "a1V" }, .{ "a0", "a0G", "a08" }, .{ "a0", "a01", "a00V" } };
    for (cases) |c| try std.testing.expectEqualStrings(c[2], try between(a, c[0], c[1]));
    var low: []const u8 = "a0";
    var high: []const u8 = "a1";
    for (0..500) |i| {
        const m = try between(a, low, high);
        try std.testing.expect(std.mem.order(u8, low, m) == .lt and std.mem.order(u8, m, high) == .lt);
        if (i % 3 == 0) low = m else high = m;
    }
}

test excerpt {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "# Head\n\n- [ ] one **bold** _it_\n- two [link](https://x.y \"t\")", "Head one bold it two link" },
        .{ "> 1. quoted\n\n---\n\n```js\ncode\n```", "quoted code" },
        .{ "Snake_case and 2 * 3 keep “_theirs_”.", "Snake_case and 2 * 3 keep “theirs”." },
        .{ "#no title, ![img](a) [not](a link)", "#no title, img [not](a link)" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try excerpt(a, c[0], max_excerpt));
}

test partWith {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const u8, bool, []const u8 }{
        .{ "Some **Tiles**, for the roof", "tiles", false, "Some Tiles, for the roof" },
        .{ "- A long text that says a lot before it gets to the\n- TILES at last", "tiles", false, "… before it gets to the TILES at last" },
        .{ "ongword and tiles", "tiles", true, "… and tiles" },
        .{ "tiles", "tiles", true, "… tiles" },
        .{ "[Shop](https://x.y/tiles)", "tiles", false, "Shop" },
        .{ "İİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİİ é tiles", "é", false, "… é tiles" },
        .{ "", "tiles", false, "" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[3], try partWith(a, c[0], &.{c[1]}, c[2]));
    var many: [60][6]u8 = @splat("tiles ".*);
    const long = try partWith(a, @ptrCast(&many), &.{"tiles"}, false);
    try std.testing.expect(std.mem.endsWith(u8, long, "…") and long.len < max_excerpt + 4);
}
