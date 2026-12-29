//! Only daily totals go to disk. Browser hashes die with the daily secret.
const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const Str = u.Str;
const A = u.A;
pub const direct = "no link, or not said";
const Counts = std.json.ArrayHashMap(usize);
const Day = struct {
    Day: Str,
    Visitors: usize = 0,
    Visits: usize = 0,
    Wrote: usize = 0,
    Online: usize = 0,
    Regions: Counts = .{},
    Sites: Counts = .{},
};
const Person = struct { last: i64 = 0, open: usize = 0, wrote: bool = false };
pub const Browser = struct {
    address: Str,
    agent: Str = "",
    language: Str = "",
    region: Str = "",
    ours: bool = false,

    pub fn key(b: Browser, secret: [16]u8) u64 {
        return u.hash(secret, &.{ b.address, b.agent, b.language });
    }
};

pub fn date(t: i64) [10]u8 {
    var tm: c.struct_tm = undefined;
    _ = c.gmtime_r(&t, &tm);
    var b: [11]u8 = undefined;
    _ = c.strftime(&b, b.len, "%Y-%m-%d", &tm);
    return b[0..10].*;
}
fn valid(s: Str) bool {
    if (s.len == 0 or s.len > 60) return false;
    for (s) |ch| if (!std.ascii.isLower(ch) and !std.ascii.isDigit(ch) and ch != '-' and ch != '.') return false;
    return true;
}
pub fn site(referer: Str, host: Str, buf: *[60]u8) Str {
    const start = (std.mem.find(u8, referer, "://") orelse return direct) + 3;
    const authority = referer[start..];
    const name = u.before(authority[0 .. std.mem.findAny(u8, authority, "/?#") orelse authority.len], ':');
    const short = if (std.ascii.startsWithIgnoreCase(name, "www.")) name[4..] else name;
    if (short.len > 60) return direct;
    const s = std.ascii.lowerString(buf, short);
    return if (!valid(s) or std.ascii.eqlIgnoreCase(s, u.before(host, ':'))) direct else s;
}
fn robot(s: Str) bool {
    for ([_]Str{ "crawl", "spider", "preview", "headless", "lighthouse", "monitor" }) |part| if (std.ascii.findIgnoreCase(s, part) != null) return true;
    for (s, 0..) |ch, i| {
        if (i + 4 > s.len) break;
        if (std.ascii.toLower(ch) == 'u' or !std.ascii.eqlIgnoreCase(s[i + 1 ..][0..3], "bot")) continue;
        if (i + 4 == s.len or (!std.ascii.isAlphanumeric(s[i + 4]) and s[i + 4] != '_')) return true;
    }
    return false;
}
fn count(a: A, in: *Counts, name: Str, n: usize, limit: bool) !void {
    const key = if (limit and in.map.count() >= 40 and !in.map.contains(name)) "others" else name;
    if (in.map.getPtr(key)) |v| v.* += n else try in.map.put(a, try a.dupe(u8, key), n);
}

pub const Visitors = struct {
    a: A,
    path: [:0]const u8 = "",
    days: std.ArrayList(Day) = .empty,
    online: usize = 0,
    changed: bool = false,
    secret: [16]u8 = undefined,
    today: std.array_hash_map.Auto(u64, Person) = .empty,
    from: std.array_hash_map.Auto(u64, usize) = .empty,

    pub fn init(a: A, path: [:0]const u8, strict: bool) !Visitors {
        var v = Visitors{ .a = a, .path = path };
        u.random(&v.secret);
        if (try u.read(a, path)) |bytes| {
            const saved = u.parse(a, []Day, bytes) catch |err| {
                if (strict) return err;
                std.log.warn("reading visitors failed, counting starts again", .{});
                const backup = try std.fmt.allocPrintSentinel(a, "{s}.broken", .{path}, 0);
                if (c.rename(path.ptr, backup.ptr) != 0) return error.Backup;
                return v;
            };
            try v.days.appendSlice(a, saved);
        }
        return v;
    }
    fn day(v: *Visitors, at: i64) !*Day {
        const name = date(at);
        if (v.days.items.len == 0 or !u.eq(v.days.items[v.days.items.len - 1].Day, &name)) {
            if (v.days.items.len >= 400) {
                var old = v.days.orderedRemove(0);
                v.a.free(old.Day);
                for ([2]*Counts{ &old.Regions, &old.Sites }) |list| {
                    for (list.map.keys()) |k| v.a.free(k);
                    list.deinit(v.a);
                }
            }
            try v.days.append(v.a, .{ .Day = try v.a.dupe(u8, &name), .Online = v.online });
            v.today.clearRetainingCapacity();
            v.from.clearRetainingCapacity();
            u.random(&v.secret);
            v.changed = true;
        }
        return &v.days.items[v.days.items.len - 1];
    }
    pub fn came(v: *Visitors, b: Browser, ref: Str, at: i64) !?u64 {
        if (b.ours or robot(b.agent)) return null;
        const d = try v.day(at);
        v.online += 1;
        v.changed = true;
        d.Online = @max(d.Online, v.online);
        const k = b.key(v.secret);
        const known = v.today.contains(k);
        if (!known) {
            const addr = u.hash(v.secret, &.{b.address});
            const n = v.from.get(addr) orelse 0;
            if (v.today.count() >= 50000 or n >= 20) return k;
            try v.from.put(v.a, addr, n + 1);
            try v.today.put(v.a, k, .{});
            d.Visitors += 1;
        }
        const p = v.today.getPtr(k).?;
        if (!known or (p.open == 0 and at - p.last > 1800)) {
            d.Visits += 1;
            try count(v.a, &d.Regions, if (valid(b.region)) b.region else "others", 1, true);
            try count(v.a, &d.Sites, if (ref.len > 0) ref else direct, 1, true);
        }
        p.open += 1;
        p.last = at;
        return k;
    }
    pub fn left(v: *Visitors, k: ?u64, at: i64) void {
        const key = k orelse return;
        _ = v.day(at) catch return;
        v.online -= 1;
        if (v.today.getPtr(key)) |p| {
            p.last = at;
            p.open -= 1;
        }
    }
    pub fn wrote(v: *Visitors, b: Browser, at: i64) !void {
        if (b.ours) return;
        const d = try v.day(at);
        const p = v.today.getPtr(b.key(v.secret)) orelse return;
        if (!p.wrote) {
            p.wrote = true;
            d.Wrote += 1;
            v.changed = true;
        }
    }
    pub fn save(v: *Visitors, a: A) !void {
        if (!v.changed) return;
        try u.write(v.path, try u.json(a, v.days.items));
        v.changed = false;
    }
    pub fn show(v: *Visitors, a: A) !Str {
        if (v.days.items.len == 0) return "Nobody has been counted yet.\n";
        var out: u.Buffer = .empty;
        var all = Day{ .Day = "All" };
        try out.appendSlice(a, "Day (UTC)    Visitors   Visits   Changed something   Most pages open\n");
        for (v.days.items[v.days.items.len -| 30..]) |d| {
            try row(a, &out, d);
            all.Visitors += d.Visitors;
            all.Visits += d.Visits;
            all.Wrote += d.Wrote;
            all.Online = @max(all.Online, d.Online);
            for (d.Regions.map.keys(), d.Regions.map.values()) |k, n| try count(a, &all.Regions, region(k), n, false);
            for (d.Sites.map.keys(), d.Sites.map.values()) |k, n| try count(a, &all.Sites, k, n, false);
        }
        try row(a, &out, all);
        try table(a, &out, "Nearest region", all.Regions);
        try table(a, &out, "Link on", all.Sites);
        return out.items;
    }
};
fn row(a: A, out: *u.Buffer, d: Day) !void {
    try out.print(a, "{s:<10}   {d:<8}   {d:<6}   {d:<17}   {d}\n", .{ d.Day, d.Visitors, d.Visits, d.Wrote, d.Online });
}
fn table(a: A, out: *u.Buffer, title: Str, list: Counts) !void {
    const Entry = struct {
        name: Str,
        n: usize,
        fn less(_: void, x: @This(), y: @This()) bool {
            return if (x.n == y.n) std.mem.lessThan(u8, x.name, y.name) else x.n > y.n;
        }
    };
    const entries = try a.alloc(Entry, list.map.count());
    var width = title.len;
    for (entries, list.map.keys(), list.map.values()) |*e, k, n| {
        e.* = .{ .name = k, .n = n };
        width = @max(width, k.len);
    }
    std.mem.sort(Entry, entries, {}, Entry.less);
    try out.print(a, "\n{s:<[1]}   Visits\n", .{ title, width });
    for (entries) |e| try out.print(a, "{s:<[1]}   {[2]d}\n", .{ e.name, width, e.n });
}
fn region(s: Str) Str {
    for ([_][2]Str{ .{ "ams", "Amsterdam" }, .{ "arn", "Stockholm" }, .{ "bom", "Mumbai" }, .{ "cdg", "Paris" }, .{ "dfw", "Dallas" }, .{ "ewr", "New Jersey" }, .{ "fra", "Frankfurt" }, .{ "gru", "Sao Paulo" }, .{ "iad", "Virginia" }, .{ "jnb", "Johannesburg" }, .{ "lax", "Los Angeles" }, .{ "lhr", "London" }, .{ "nrt", "Tokyo" }, .{ "ord", "Chicago" }, .{ "sin", "Singapore" }, .{ "sjc", "San Jose" }, .{ "syd", "Sydney" }, .{ "yyz", "Toronto" } }) |r| if (u.eq(s, r[0])) return r[1];
    return s;
}
