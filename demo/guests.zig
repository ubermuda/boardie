//! The reader sees the same install as everybody else. Only the session and
//! name are different on each page. Keep the Boardie cookies private.
const std = @import("std");
const u = @import("common.zig");
const http = @import("http.zig");
const A = u.A;
const Str = u.Str;
const Browser = @import("visitors.zig").Browser;
const eq = u.eq;
pub const moods = "Bold Brave Breezy Bright Calm Cheerful Clever Cozy Curious Dapper Dreamy Eager Friendly Gentle Graceful Happy Honest Humble Jolly Kind Lively Lucky Mellow Merry Nimble Patient Playful Plucky Polite Proud Quiet Sleepy Spirited Sunny Swift Thoughtful Tidy Whimsical Witty Zesty";
pub const birds = "Avocet Blackbird Finch Flamingo Goldfinch Heron Hummingbird Kestrel Kingfisher Lark Magpie Nightingale Osprey Owl Pelican Penguin Plover Puffin Robin Sparrow Starling Swallow Toucan Woodpecker Wren";
pub const Guest = struct {
    name: Str,
    id: Str,
    auth: Str,
    me: Str,
    joined: bool = false,
    joining: u.Lock = .{},
    token: [32]u8 = @splat(0),
    known: bool = false,
    seen: usize = 0,
    open: usize = 0,
    pub fn remember(g: *Guest, a: A, headers: Str) !Str {
        if (eq(http.cookie(headers, "demo") orelse "", &g.token)) return "";
        return u.fmt(a, "Set-Cookie: demo={s}; Path=/; HttpOnly; SameSite=Lax{s}\r\n", .{ g.token, secure(headers) });
    }
};
pub fn secure(headers: Str) Str {
    return if (eq(http.header(headers, "X-Forwarded-Proto"), "https")) "; Secure" else "";
}
pub const Guests = struct {
    all: []Guest,
    secret: [16]u8 = undefined,
    clock: usize = 0,
    browsers: std.array_hash_map.Auto(u64, *Guest) = .empty,
    pub fn init(all: []Guest) Guests {
        var result = Guests{ .all = all };
        u.random(&result.secret);
        for (all, 0..) |*g, i| {
            var n: u32 = undefined;
            u.random(std.mem.asBytes(&n));
            std.mem.swap(Guest, g, &all[n % (i + 1)]);
        }
        return result;
    }
    pub fn who(gs: *Guests, a: A, b: Browser, token: Str, page: bool) !*Guest {
        gs.clock += 1;
        if (token.len == 32) for (gs.all) |*g| {
            if (g.seen != 0 and eq(&g.token, token)) {
                g.known = true;
                g.seen = gs.clock;
                return g;
            }
        };
        const key = b.key(gs.secret);
        if (gs.browsers.get(key)) |g| {
            if (!page or !g.known) {
                g.seen = gs.clock;
                return g;
            }
        }
        var p = &gs.all[0];
        for (gs.all) |*g| {
            if ((g.open == 0 and p.open != 0) or ((g.open == 0) == (p.open == 0) and g.seen < p.seen)) p = g;
        }
        if (p.open == 0) {
            var i = gs.browsers.count();
            while (i > 0) {
                i -= 1;
                if (gs.browsers.values()[i] == p) gs.browsers.swapRemoveAt(i);
            }
            var nonce: [16]u8 = undefined;
            u.random(&nonce);
            p.token = std.fmt.bytesToHex(nonce, .lower);
            p.known = false;
        }
        if (gs.browsers.count() >= 50000) gs.browsers.swapRemoveAt(0);
        try gs.browsers.put(a, key, p);
        p.seen = gs.clock;
        return p;
    }
    pub fn back(gs: *Guests) void {
        for (gs.all) |*g| g.joined = false;
    }
};
pub fn mark(a: A, text: Str, everybody: Str, page: bool, host: Str) !Str {
    if (everybody.len == 0 or std.mem.count(u8, text, everybody) != 1) return error.PersonMissing;
    var out: Str = try std.mem.replaceOwned(u8, a, text, everybody, "\x00m");
    if (!page) return out;
    for (host) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, ".:-[]", ch) == null) return error.BadHost;
    out = try std.mem.replaceOwned(u8, a, out, "</head>", "<link rel=\"stylesheet\" href=\"/demo.css\"><script src=\"/demo.js\" defer></script></head>");
    out = try std.mem.replaceOwned(u8, a, out, "</body>", "<div class=\"demo\"><p><span>You’re </span><b>\x00n</b></p><a href=\"" ++ @import("filter.zig").source ++ "\" target=\"_blank\" rel=\"noopener\">Get Boardie on GitHub</a></div></body>");
    return std.mem.replaceOwned(u8, a, out, "content=\"http://" ++ http.inside ++ "/", try u.fmt(a, "content=\"https://{s}/", .{host}));
}
