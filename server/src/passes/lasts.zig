const std = @import("std");

/// How long a description may be kept, from its cache-control header.
pub const Lasts = struct {
    keep: bool = true,
    must_ask: bool = false,
    seconds: i64 = 3600,

    pub fn read(header: []const u8) Lasts {
        var out: Lasts = .{};
        var shared = false;
        var never = false;
        var it = std.mem.splitScalar(u8, header, ',');
        while (it.next()) |x| {
            const part = std.mem.trim(u8, x, " \t");
            const eq = std.mem.findScalar(u8, part, '=') orelse part.len;
            const name = part[0..eq];
            const n = std.fmt.parseInt(u32, std.mem.trim(u8, part[@min(eq + 1, part.len)..], "\" "), 10) catch 0;
            const is = std.ascii.eqlIgnoreCase;
            if (is(name, "no-store") or (is(name, "private") and eq == part.len)) out.keep = false;
            if (is(name, "no-cache") and eq == part.len) never = true;
            if (is(name, "must-revalidate") or is(name, "proxy-revalidate")) out.must_ask = true;
            if (is(name, "max-age") and !shared) out.seconds = n;
            if (is(name, "s-maxage")) {
                shared = true;
                out.must_ask = true;
                out.seconds = n;
            }
        }
        if (never) out = .{ .keep = out.keep, .must_ask = true, .seconds = 0 };
        out.seconds = @min(out.seconds, 24 * 3600);
        return out;
    }
};

test Lasts {
    const t = std.testing;
    try t.expectEqual(Lasts{}, Lasts.read(""));
    try t.expectEqual(Lasts{ .seconds = 60 }, Lasts.read("public, Max-Age=60"));
    try t.expectEqual(Lasts{ .seconds = 24 * 3600 }, Lasts.read("max-age=99999999"));
    try t.expectEqual(Lasts{ .seconds = 5, .must_ask = true }, Lasts.read("s-maxage=5, max-age=60"));
    try t.expectEqual(Lasts{ .seconds = 0, .must_ask = true }, Lasts.read("no-cache, max-age=60"));
    try t.expect(!Lasts.read("no-store").keep);
}
