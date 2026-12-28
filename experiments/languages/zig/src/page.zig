//! What a page says it is called. It reads HTML in the same way as Go's library, up to the title.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const rules = @import("rules.zig");

/// How much of a page is read, because a title can come late.
pub const largest = 1 << 20;

const Token = enum { failed, text, start, self_closing, other };
const Part = struct { from: usize = 0, to: usize = 0 };
const Attribute = struct { key: Part, value: Part };

const Tokenizer = struct {
    a: Allocator,
    /// Where the rest comes from, if there can be more.
    from: ?*Io.Reader = null,
    all: std.ArrayList(u8) = .empty,
    /// What the token is made of, and what it is about: the text, or the name of a tag.
    raw: Part = .{},
    data: Part = .{},
    /// The tag that everything is text in until it ends, such as script.
    inside: []const u8 = "",
    is_raw: bool = false,
    attributes: std.ArrayList(Attribute) = .empty,
    names: std.StringHashMapUnmanaged(void) = .empty,
    ended: bool = false,

    const End = error{ End, OutOfMemory };

    fn more(z: *Tokenizer) Allocator.Error!bool {
        const r = z.from orelse return false;
        const left = largest - z.all.items.len;
        if (left == 0) return false;
        const got = r.peekGreedy(1) catch {
            // Never again: when it was stopped, the next time would wait.
            z.from = null;
            return false;
        };
        const some = got[0..@min(got.len, left)];
        try z.all.appendSlice(z.a, some);
        r.toss(some.len);
        return true;
    }

    fn byte(z: *Tokenizer) End!u8 {
        if (z.ended) return error.End;
        if (z.raw.to == z.all.items.len and !try z.more() or z.raw.to - z.raw.from + 1 >= largest) {
            z.ended = true;
            return error.End;
        }
        defer z.raw.to += 1;
        return z.all.items[z.raw.to];
    }

    fn slice(z: *const Tokenizer, p: Part) []const u8 {
        return z.all.items[p.from..p.to];
    }

    fn skipSpace(z: *Tokenizer) End!void {
        while (space(try z.byte())) {}
        z.raw.to -= 1;
    }

    /// Everything up to the end of the tag it is in.
    fn text(z: *Tokenizer) Allocator.Error!void {
        (if (eql(u8, z.inside, "script")) z.script() else z.untilEnd()) catch |e| if (e == error.OutOfMemory) return error.OutOfMemory;
        z.data.to = z.raw.to;
        z.is_raw = !eql(u8, z.inside, "textarea") and !eql(u8, z.inside, "title");
        z.inside = "";
    }

    fn untilEnd(z: *Tokenizer) End!void {
        while (true) {
            if (try z.byte() != '<') continue;
            if (try z.byte() != '/') {
                z.raw.to -= 1;
                continue;
            }
            if (try z.endTag()) return;
        }
    }

    /// Whether the tag that it is in ends here. Then it goes back to the start of that.
    fn endTag(z: *Tokenizer) End!bool {
        for (z.inside) |c| if (std.ascii.toLower(try z.byte()) != c) {
            z.raw.to -= 1;
            return false;
        };
        const c = try z.byte();
        if (space(c) or c == '/' or c == '>') {
            z.raw.to -= 3 + z.inside.len;
            return true;
        }
        z.raw.to -= 1;
        return false;
    }

    const Script = enum { data, less, start, start_dash, escaped, dash, dash_dash, escaped_less, double_start, double, double_dash, double_dash_dash, double_less, double_end };

    fn script(z: *Tokenizer) End!void {
        next: switch (Script.data) {
            .data => continue :next if (try z.byte() == '<') .less else .data,
            .less => switch (try z.byte()) {
                '/' => {
                    if (try z.endTag()) return;
                    continue :next .data;
                },
                '!' => continue :next .start,
                else => {
                    z.raw.to -= 1;
                    continue :next .data;
                },
            },
            .start, .start_dash => |s| {
                if (try z.byte() == '-') continue :next if (s == .start) .start_dash else .dash_dash;
                z.raw.to -= 1;
                continue :next .data;
            },
            .escaped => continue :next switch (try z.byte()) {
                '-' => .dash,
                '<' => .escaped_less,
                else => .escaped,
            },
            .dash => continue :next switch (try z.byte()) {
                '-' => .dash_dash,
                '<' => .escaped_less,
                else => .escaped,
            },
            .dash_dash => continue :next switch (try z.byte()) {
                '-' => .dash_dash,
                '<' => .escaped_less,
                '>' => .data,
                else => .escaped,
            },
            .escaped_less => switch (try z.byte()) {
                '/' => {
                    if (try z.endTag()) return;
                    continue :next .escaped;
                },
                'a'...'z', 'A'...'Z' => continue :next .double_start,
                else => {
                    z.raw.to -= 1;
                    continue :next .data;
                },
            },
            .double_start => {
                z.raw.to -= 1;
                for ("script") |x| if (std.ascii.toLower(try z.byte()) != x) {
                    z.raw.to -= 1;
                    continue :next .escaped;
                };
                const c = try z.byte();
                if (space(c) or c == '/' or c == '>') continue :next .double;
                z.raw.to -= 1;
                continue :next .escaped;
            },
            .double => continue :next switch (try z.byte()) {
                '-' => .double_dash,
                '<' => .double_less,
                else => .double,
            },
            .double_dash => continue :next switch (try z.byte()) {
                '-' => .double_dash_dash,
                '<' => .double_less,
                else => .double,
            },
            .double_dash_dash => continue :next switch (try z.byte()) {
                '-' => .double_dash_dash,
                '<' => .double_less,
                '>' => .data,
                else => .double,
            },
            .double_less => {
                if (try z.byte() == '/') continue :next .double_end;
                z.raw.to -= 1;
                continue :next .double;
            },
            .double_end => {
                if (!try z.endTag()) continue :next .double;
                z.raw.to += "</script>".len;
                continue :next .escaped;
            },
        }
    }

    fn untilAngle(z: *Tokenizer) End!void {
        while (try z.byte() != '>') {}
    }

    fn comment(z: *Tokenizer) End!void {
        var dashes: usize = 0;
        var beginning = true;
        while (true) {
            switch (try z.byte()) {
                '-' => {
                    dashes += 1;
                    continue;
                },
                '>' => if (dashes >= 2 or beginning) return,
                '!' => if (dashes >= 2) switch (try z.byte()) {
                    '>' => return,
                    '-' => {
                        dashes = 1;
                        beginning = false;
                        continue;
                    },
                    else => {},
                },
                else => {},
            }
            dashes = 0;
            beginning = false;
        }
    }

    /// After <!, which is a comment or a doctype. Neither has anything to say here.
    fn declaration(z: *Tokenizer) End!void {
        const first, const second = .{ try z.byte(), try z.byte() };
        if (first == '-' and second == '-') return z.comment();
        z.raw.to -= 2;
        return z.untilAngle();
    }

    /// The rest of a tag. The attributes stay only for those that something is asked about.
    fn tag(z: *Tokenizer, start: bool) End!void {
        z.attributes.clearRetainingCapacity();
        z.names.clearRetainingCapacity();
        z.data.from = z.raw.to - 1;
        while (true) {
            const c = try z.byte();
            if (!space(c) and c != '/' and c != '>') continue;
            z.data.to = z.raw.to - 1;
            if (!space(c)) z.raw.to -= 1;
            break;
        }
        const keep = start and (z.called("title") or z.called("body") or z.called("meta"));
        try z.skipSpace();
        while (try z.byte() != '>') {
            z.raw.to -= 1;
            var at: Attribute = .{ .key = .{ .from = z.raw.to }, .value = .{} };
            while (true) {
                const c = try z.byte();
                if (!space(c) and c != '/' and c != '>' and (c != '=' or at.key.from + 1 == z.raw.to)) continue;
                z.raw.to -= 1;
                at.key.to = z.raw.to;
                break;
            }
            at.value = try z.value();
            if (keep and at.key.from != at.key.to) {
                const name = try std.ascii.allocLowerString(z.a, z.slice(at.key));
                if (!(try z.names.getOrPut(z.a, name)).found_existing) try z.attributes.append(z.a, at);
            }
            try z.skipSpace();
        }
    }

    fn value(z: *Tokenizer) End!Part {
        const none: Part = .{ .from = z.raw.to, .to = z.raw.to };
        try z.skipSpace();
        const c = try z.byte();
        if (c == '/') return none;
        if (c != '=') {
            z.raw.to -= 1;
            return none;
        }
        try z.skipSpace();
        const quote = try z.byte();
        if (quote == '>') {
            z.raw.to -= 1;
            return none;
        }
        if (quote == '"' or quote == '\'') {
            const from = z.raw.to;
            while (try z.byte() != quote) {}
            return .{ .from = from, .to = z.raw.to - 1 };
        }
        const from = z.raw.to - 1;
        while (true) {
            const x = try z.byte();
            if (!space(x) and x != '>') continue;
            defer if (x == '>') {
                z.raw.to -= 1;
            };
            return .{ .from = from, .to = z.raw.to - 1 };
        }
    }

    fn called(z: *const Tokenizer, name: []const u8) bool {
        return std.ascii.eqlIgnoreCase(z.slice(z.data), name);
    }

    fn startTag(z: *Tokenizer) End!Token {
        try z.tag(true);
        for ([_][]const u8{ "iframe", "noembed", "noframes", "noscript", "plaintext", "script", "style", "textarea", "title", "xmp" }) |x| if (z.called(x)) {
            z.inside = x;
        };
        const before = z.raw.to - 2;
        if (z.all.items[before] != '/') return .start;
        // The slash can be the end of a value.
        const last = z.attributes.getLastOrNull() orelse return .self_closing;
        return if (before == last.value.to -% 1) .start else .self_closing;
    }

    fn next(z: *Tokenizer) Allocator.Error!Token {
        z.raw.from = z.raw.to;
        z.data = .{ .from = z.raw.to, .to = z.raw.to };
        if (z.ended) return .failed;
        if (z.inside.len > 0) {
            if (eql(u8, z.inside, "plaintext")) {
                while (z.byte()) |_| {} else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
                z.data.to = z.raw.to;
                z.is_raw = true;
            } else try z.text();
            if (z.data.to > z.data.from) return .text;
        }
        z.is_raw = false;
        return z.usual() catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return .failed;
        };
    }

    fn usual(z: *Tokenizer) End!Token {
        while (true) {
            // What is text up to the end says nothing here, outside a title.
            if (try z.byte() != '<') continue;
            const c = try z.byte();
            if (!std.ascii.isAlphabetic(c) and c != '/' and c != '!' and c != '?') {
                z.raw.to -= 1;
                continue;
            }
            if (z.raw.from < z.raw.to - 2) {
                z.raw.to -= 2;
                z.data.to = z.raw.to;
                return .text;
            }
            switch (c) {
                '!' => z.declaration() catch |e| if (e == error.OutOfMemory) return e,
                '?' => z.untilAngle() catch |e| if (e == error.OutOfMemory) return e,
                '/' => {
                    const x = try z.byte();
                    if (std.ascii.isAlphabetic(x)) try z.tag(false) else if (x != '>') {
                        z.raw.to -= 1;
                        try z.untilAngle();
                    }
                },
                else => return z.startTag(),
            }
            return .other;
        }
    }
};

fn space(c: u8) bool {
    return switch (c) {
        ' ', '\n', '\r', '\t', 0x0c => true,
        else => false,
    };
}

/// The first title before the page itself starts, on one line, or nothing.
pub fn title(a: Allocator, from: *Io.Reader, kind: []const u8) Allocator.Error![]const u8 {
    var z: Tokenizer = .{ .a = a, .from = from };
    while (z.all.items.len < 1024) if (!try z.more()) {
        if (z.all.items.len == 0) return "";
        break;
    };
    const encoding = try encodingOf(a, z.all.items[0..@min(z.all.items.len, 1024)], kind);
    if (encoding == .unknown) return "";
    while (true) switch (try z.next()) {
        .failed => return "",
        .start => if (z.called("title")) {
            if (try z.next() != .text) return "";
            var s = try encoding.decode(a, z.slice(z.data)) orelse return "";
            s = try std.mem.replaceOwned(u8, a, s, "\x00", "\u{fffd}");
            return rules.joined(a, try unescape(a, s, false));
        } else if (z.called("body")) return "",
        else => {},
    };
}

// Entities

const entities = @embedFile("entities.txt");

/// What a name such as amp; stands for: one or two characters in hexadecimal.
fn entity(name: []const u8) ?[]const u8 {
    var from: usize, var to: usize = .{ 0, entities.len };
    while (from < to) {
        const middle = from + (to - from) / 2;
        const start = if (std.mem.findScalarLast(u8, entities[from..middle], '\n')) |i| from + i + 1 else from;
        const end = std.mem.findScalarPos(u8, entities, start, '\n').?;
        const line = entities[start..end];
        const gap = std.mem.findScalar(u8, line, ' ').?;
        switch (std.mem.order(u8, name, line[0..gap])) {
            .eq => return line[gap + 1 ..],
            .lt => to = start,
            .gt => from = end + 1,
        }
    }
    return null;
}

fn unescape(a: Allocator, s: []const u8, attribute: bool) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) {
        const amp = std.mem.findScalarPos(u8, s, i, '&') orelse s.len;
        try out.appendSlice(a, s[i..amp]);
        i = amp;
        if (i == s.len) break;
        const n = try one(a, &out, s[i..], attribute);
        if (n == 0) try out.append(a, '&');
        i += @max(n, 1);
    }
    return out.items;
}

/// Adds what the entity at the start stands for, and returns its length. That is 0 when there is none.
fn one(a: Allocator, out: *std.ArrayList(u8), s: []const u8, attribute: bool) Allocator.Error!usize {
    if (s.len > 2 and s[1] == '#') {
        const hex = s[2] == 'x' or s[2] == 'X';
        const from: usize = if (hex) 3 else 2;
        const base: u8 = if (hex) 16 else 10;
        var i = from;
        var x: u32 = 0;
        while (i < s.len) : (i += 1) {
            const d = std.fmt.charToDigit(s[i], base) catch break;
            if (x <= 0x10ffff) x = x * base + d;
        }
        if (i == from) return 0;
        if (i < s.len and s[i] == ';') i += 1;
        try add(a, out, if (x >= 0x80 and x < 0xa0) windows1252[x - 0x80] else if (x == 0 or x > 0x10ffff) 0xfffd else @intCast(x));
        return i;
    }
    var i: usize = 1;
    while (i < s.len and std.ascii.isAlphanumeric(s[i])) i += 1;
    if (i < s.len and s[i] == ';') i += 1;
    const name = s[1..i];
    if (name.len == 0 or attribute and name[name.len - 1] != ';' and i < s.len and s[i] == '=') return 0;
    if (entity(name)) |x| {
        try addAll(a, out, x);
        return i;
    }
    // Some work without the semicolon, whatever comes after them.
    if (!attribute) {
        var n = @min(name.len - 1, 6);
        while (n > 1) : (n -= 1) if (entity(name[0..n])) |x| {
            try addAll(a, out, x);
            return n + 1;
        };
    }
    return 0;
}

fn addAll(a: Allocator, out: *std.ArrayList(u8), hex: []const u8) Allocator.Error!void {
    var parts = std.mem.splitScalar(u8, hex, ' ');
    while (parts.next()) |x| try add(a, out, std.fmt.parseInt(u21, x, 16) catch unreachable);
}

fn add(a: Allocator, out: *std.ArrayList(u8), c: u21) Allocator.Error!void {
    var b: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(c, &b) catch return out.appendSlice(a, "\u{fffd}");
    try out.appendSlice(a, b[0..n]);
}

// Encodings

/// What 0x80 to 0x9f are in Windows-1252. The others are the same characters as in Unicode.
const windows1252 = [32]u21{
    0x20ac, 0x81,   0x201a, 0x192,  0x201e, 0x2026, 0x2020, 0x2021, 0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f,
    0x90,   0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, 0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178,
};

/// The names that pages use, after the one that the system knows it by.
const labels =
    \\IBM866 866 cp866 csibm866 ibm866
    \\ISO-8859-2 csisolatin2 iso-8859-2 iso-ir-101 iso8859-2 iso88592 iso_8859-2 iso_8859-2:1987 l2 latin2
    \\ISO-8859-3 csisolatin3 iso-8859-3 iso-ir-109 iso8859-3 iso88593 iso_8859-3 iso_8859-3:1988 l3 latin3
    \\ISO-8859-4 csisolatin4 iso-8859-4 iso-ir-110 iso8859-4 iso88594 iso_8859-4 iso_8859-4:1988 l4 latin4
    \\ISO-8859-5 csisolatincyrillic cyrillic iso-8859-5 iso-ir-144 iso8859-5 iso88595 iso_8859-5 iso_8859-5:1988
    \\ISO-8859-6 arabic asmo-708 csiso88596e csiso88596i csisolatinarabic ecma-114 iso-8859-6 iso-8859-6-e iso-8859-6-i iso-ir-127 iso8859-6 iso88596 iso_8859-6 iso_8859-6:1987
    \\ISO-8859-7 csisolatingreek ecma-118 elot_928 greek greek8 iso-8859-7 iso-ir-126 iso8859-7 iso88597 iso_8859-7 iso_8859-7:1987 sun_eu_greek
    \\ISO-8859-8 csiso88598e csisolatinhebrew hebrew iso-8859-8 iso-8859-8-e iso-ir-138 iso8859-8 iso88598 iso_8859-8 iso_8859-8:1988 visual csiso88598i iso-8859-8-i logical
    \\ISO-8859-10 csisolatin6 iso-8859-10 iso-ir-157 iso8859-10 iso885910 l6 latin6
    \\ISO-8859-13 iso-8859-13 iso8859-13 iso885913
    \\ISO-8859-14 iso-8859-14 iso8859-14 iso885914
    \\ISO-8859-15 csisolatin9 iso-8859-15 iso8859-15 iso885915 iso_8859-15 l9
    \\ISO-8859-16 iso-8859-16
    \\KOI8-R cskoi8r koi koi8 koi8-r koi8_r
    \\KOI8-U koi8-ru koi8-u
    \\MACINTOSH csmacintosh mac macintosh x-mac-roman
    \\MAC-CYRILLIC x-mac-cyrillic x-mac-ukrainian
    \\CP874 dos-874 iso-8859-11 iso8859-11 iso885911 tis-620 windows-874
    \\CP1250 cp1250 windows-1250 x-cp1250
    \\CP1251 cp1251 windows-1251 x-cp1251
    \\CP1253 cp1253 windows-1253 x-cp1253
    \\CP1254 cp1254 csisolatin5 iso-8859-9 iso-ir-148 iso8859-9 iso88599 iso_8859-9 iso_8859-9:1989 l5 latin5 windows-1254 x-cp1254
    \\CP1255 cp1255 windows-1255 x-cp1255
    \\CP1256 cp1256 windows-1256 x-cp1256
    \\CP1257 cp1257 windows-1257 x-cp1257
    \\CP1258 cp1258 windows-1258 x-cp1258
    \\GBK chinese csgb2312 csiso58gb231280 gb2312 gb_2312 gb_2312-80 gbk iso-ir-58 x-gbk
    \\GB18030 gb18030
    \\BIG5-HKSCS big5 big5-hkscs cn-big5 csbig5 x-x-big5
    \\EUC-JP cseucpkdfmtjapanese euc-jp x-euc-jp
    \\CP932 csshiftjis ms932 ms_kanji shift-jis shift_jis sjis windows-31j x-sjis
    \\CP949 cseuckr csksc56011987 euc-kr iso-ir-149 korean ks_c_5601-1987 ks_c_5601-1989 ksc5601 ksc_5601 windows-949
    \\utf-8 unicode-1-1-utf-8 unicode11utf8 unicode20utf8 utf-8 utf8 x-unicode20utf8
    \\windows-1252 ansi_x3.4-1968 ascii cp1252 cp819 csisolatin1 ibm819 iso-8859-1 iso-ir-100 iso8859-1 iso88591 iso_8859-1 iso_8859-1:1987 l1 latin1 us-ascii windows-1252 x-cp1252
    \\utf-16 unicodefffe utf-16be csunicode iso-10646-ucs-2 ucs-2 unicode unicodefeff utf-16 utf-16le
    \\unknown csiso2022jp iso-2022-jp csiso2022kr hz-gb-2312 iso-2022-cn iso-2022-cn-ext iso-2022-kr replacement x-user-defined
;

extern "c" fn iconv_open(to: [*:0]const u8, from: [*:0]const u8) usize;
extern "c" fn iconv(cd: usize, in: *?[*]const u8, in_left: *usize, out: *?[*]u8, out_left: *usize) usize;
extern "c" fn iconv_close(cd: usize) c_int;

const Encoding = union(enum) {
    /// UTF-8 that nobody said it was, where a mistake makes it unusable.
    guessed,
    utf8,
    utf16,
    windows1252,
    system: []const u8,
    /// Those that the title can't be found in, because "<" can be something else.
    unknown,

    fn of(a: Allocator, label: []const u8) Allocator.Error!?Encoding {
        const name = try rules.lower(a, rules.trim(label));
        if (name.len == 0) return null;
        var lines = std.mem.splitScalar(u8, labels, '\n');
        while (lines.next()) |line| {
            var words = std.mem.splitScalar(u8, line, ' ');
            const known = words.next().?;
            while (words.next()) |w| if (eql(u8, w, name)) {
                if (eql(u8, known, "utf-8")) return .utf8;
                if (eql(u8, known, "utf-16")) return .utf16;
                if (eql(u8, known, "windows-1252")) return .windows1252;
                if (eql(u8, known, "unknown")) return .unknown;
                return .{ .system = known };
            };
        }
        return null;
    }

    /// The text as UTF-8, or null when the system can't do that.
    fn decode(e: Encoding, a: Allocator, s: []const u8) Allocator.Error!?[]const u8 {
        var out: std.ArrayList(u8) = .empty;
        switch (e) {
            .guessed => return s,
            .unknown, .utf16 => return null,
            .utf8 => try out.print(a, "{f}", .{std.unicode.fmtUtf8(s)}),
            .windows1252 => {
                for (s) |c| try add(a, &out, if (c >= 0x80 and c < 0xa0) windows1252[c - 0x80] else c);
                return try withoutControls(a, out.items);
            },
            .system => |name| {
                const cd = iconv_open("UTF-8", try a.dupeSentinel(u8, name, 0));
                if (cd == std.math.maxInt(usize)) return null;
                defer _ = iconv_close(cd);
                var in: ?[*]const u8 = s.ptr;
                var left = s.len;
                while (left > 0) {
                    try out.ensureUnusedCapacity(a, 64 + left);
                    const free = out.unusedCapacitySlice();
                    var to: ?[*]u8 = free.ptr;
                    var space_left = free.len;
                    const failed = iconv(cd, &in, &left, &to, &space_left) == std.math.maxInt(usize);
                    out.items.len += free.len - space_left;
                    // Full, or something that isn't in this encoding.
                    if (failed and space_left >= 16) {
                        try out.appendSlice(a, "\u{fffd}");
                        in = in.? + 1;
                        left -= 1;
                    }
                }
                return try withoutControls(a, out.items);
            },
        }
        return out.items;
    }
};

/// U+0080 to U+009F are no characters that show. Go's library says that these encodings don't have them.
fn withoutControls(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const control = s[i] == 0xc2 and s[i + 1] < 0xa0;
        try out.appendSlice(a, if (control) "\u{fffd}" else s[i..][0..1]);
        i += @intFromBool(control);
    }
    return out.items;
}

/// In which encoding a page is, by its start and what the server says.
fn encodingOf(a: Allocator, start: []const u8, kind: []const u8) Allocator.Error!Encoding {
    if (std.mem.startsWith(u8, start, "\xfe\xff") or std.mem.startsWith(u8, start, "\xff\xfe")) return .unknown;
    if (std.mem.startsWith(u8, start, "\xef\xbb\xbf")) return .utf8;
    if (try mediaType(a, kind)) |m| if (m.charset) |c| if (try Encoding.of(a, c)) |e| return if (e == .utf16) .unknown else e;
    if (try declared(a, start)) |e| return if (e == .utf16) .guessed else e;
    // A character that was cut off at the end doesn't count.
    var s = start;
    var i = s.len;
    while (i > 0 and i + 3 > start.len) {
        i -= 1;
        if (start[i] < 0x80) break;
        if (start[i] & 0xc0 != 0x80) {
            s = start[0..i];
            break;
        }
    }
    const high = for (s) |c| {
        if (c >= 0x80) break true;
    } else false;
    return if (high and std.unicode.utf8ValidateSlice(s)) .guessed else .windows1252;
}

/// What the page says in <meta charset=…>, or as if it were a header.
fn declared(a: Allocator, start: []const u8) Allocator.Error!?Encoding {
    var z: Tokenizer = .{ .a = a };
    try z.all.appendSlice(a, start);
    while (true) {
        const t = try z.next();
        if (t == .failed) return null;
        if (t != .start and t != .self_closing or !z.called("meta")) continue;
        var found: ?Encoding = null;
        var pragma = false;
        var needs: ?bool = null;
        for (z.attributes.items) |x| {
            const key = z.slice(x.key);
            const value = try std.ascii.allocLowerString(a, try unescape(a, z.slice(x.value), true));
            if (std.ascii.eqlIgnoreCase(key, "http-equiv")) {
                if (eql(u8, value, "content-type")) pragma = true;
            } else if (std.ascii.eqlIgnoreCase(key, "content")) {
                if (found == null) if (charsetIn(value)) |c| if (try Encoding.of(a, c)) |e| {
                    found = e;
                    needs = true;
                };
            } else if (std.ascii.eqlIgnoreCase(key, "charset")) {
                found = try Encoding.of(a, value);
                needs = false;
            }
        }
        if (needs orelse continue and !pragma) continue;
        if (found) |e| return e;
    }
}

fn charsetIn(given: []const u8) ?[]const u8 {
    var s = given;
    while (std.mem.find(u8, s, "charset")) |i| {
        s = std.mem.trimStart(u8, s[i + "charset".len ..], " \t\n\x0c\r");
        if (s.len == 0 or s[0] != '=') continue;
        s = std.mem.trimStart(u8, s[1..], " \t\n\x0c\r");
        if (s.len == 0) return null;
        if (s[0] == '"' or s[0] == '\'') return s[1 .. std.mem.findScalarPos(u8, s, 1, s[0]) orelse return null];
        return s[0 .. std.mem.findAny(u8, s, "; \t\n\x0c\r") orelse s.len];
    }
    return null;
}

/// The type in a Content-Type header, and the encoding it names.
pub const MediaType = struct { type: []const u8, charset: ?[]const u8 = null };

pub fn mediaType(a: Allocator, header: []const u8) Allocator.Error!?MediaType {
    const semicolon = std.mem.findScalar(u8, header, ';') orelse header.len;
    var out: MediaType = .{ .type = try std.ascii.allocLowerString(a, std.mem.trim(u8, header[0..semicolon], " \t\r\n")) };
    const only = out;
    var s = std.mem.trimStart(u8, header[semicolon..], " \t\r\n");
    while (s.len > 0) {
        if (s[0] != ';') return only;
        s = std.mem.trimStart(u8, s[1..], " \t\r\n");
        // One more at the end is fine.
        if (s.len == 0) break;
        const name = s[0..tokenLen(s)];
        s = std.mem.trimStart(u8, s[name.len..], " \t\r\n");
        if (name.len == 0 or s.len == 0 or s[0] != '=') return only;
        s = std.mem.trimStart(u8, s[1..], " \t\r\n");
        var value: std.ArrayList(u8) = .empty;
        if (s.len > 0 and s[0] == '"') {
            var i: usize = 1;
            while (true) : (i += 1) {
                if (i >= s.len or s[i] == '\r' or s[i] == '\n') return only;
                if (s[i] == '"') break;
                if (s[i] == '\\' and i + 1 < s.len and s[i + 1] < 0x80 and std.mem.findScalar(u8, "()<>@,;:\\\"/[]?=", s[i + 1]) != null) i += 1;
                try value.append(a, s[i]);
            }
            s = s[i + 1 ..];
        } else {
            const n = tokenLen(s);
            if (n == 0) return only;
            try value.appendSlice(a, s[0..n]);
            s = s[n..];
        }
        s = std.mem.trimStart(u8, s, " \t\r\n");
        if (!std.ascii.eqlIgnoreCase(name, "charset")) continue;
        if (out.charset) |c| if (!eql(u8, c, value.items)) return null;
        out.charset = value.items;
    }
    return out;
}

fn tokenLen(s: []const u8) usize {
    for (s, 0..) |c, i| if (c <= ' ' or c >= 0x7f or std.mem.findScalar(u8, "()<>@,;:\\\"/[]?=", c) != null) return i;
    return s.len;
}

test title {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // What Go's library makes of them. page_test.txt was written by it.
    var lines = std.mem.splitScalar(u8, @embedFile("page_test.txt"), '\n');
    var n: usize = 0;
    while (lines.next()) |line| if (line.len > 0) {
        n += 1;
        const x = try std.json.parseFromSliceLeaky(struct { kind: []const u8, page: []const u8, title: []const u8 }, a, line, .{});
        const page = try a.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(x.page));
        try std.base64.standard.Decoder.decode(page, x.page);
        var from: Io.Reader = .fixed(page);
        errdefer std.debug.print("{s}\n{s}\n", .{ x.kind, page });
        try t.expectEqualStrings(x.title, try title(a, &from, x.kind));
    };
    try t.expect(n > 50);
}
