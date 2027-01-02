//! Resolve the public routes before forwarding. Do not let the public request
//! choose the internal identity, path, headers, or encoding of its JSON body.
const std = @import("std");
const u = @import("common.zig");
const A = u.A;
const Str = u.Str;
const eq = u.eq;
const any = u.any;
const date = @import("visitors.zig").date;
pub const session = "/api/v1/session";
pub const source = "https://github.com/ubermuda/boardie";
pub const Route = enum { read, page, events, session, write, new_card, new_other, agents, seen, redirect, deny, health, robots, style, script, source };
pub fn route(verb: Str, path: Str) Route {
    if (eq(path, "/healthz")) return .health;
    if (eq(path, "/")) return .redirect;
    if (eq(path, "/robots.txt")) return .robots;
    if (eq(path, "/demo.css")) return .style;
    if (eq(path, "/demo.js")) return .script;
    if (eq(path, "/source.tar.gz")) return .source;
    const api = u.starts(path, "/api/");
    const get = eq(verb, "GET") or (!api and eq(verb, "HEAD"));
    const no: Route = if (get and !api) .redirect else .deny;
    if (!u.starts(path, "/") or u.has(path, "..") or std.mem.findAny(u8, path, "%#\\ \r\n\t") != null) return no;
    if (get and !api) {
        if (any(path, "/icon.svg /favicon.png /icon-192.png /icon-512.png /icon-maskable-512.png /apple-touch-icon.png /manifest.json /licenses.txt")) return .read;
        if (std.mem.cutPrefix(u8, path, "/assets/")) |file| if (file.len > 0 and !u.has(file, "/")) return .read;
        if (std.mem.cutPrefix(u8, path, "/b/")) |code| {
            // A view comes after the code of its board.
            for ([_]Str{ u.before(code, '/'), u.after(code, '/') }) |part| {
                for (part) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-') return no;
            }
            if (u.before(code, '/').len > 0 and !std.mem.endsWith(u8, code, "/")) return .page;
        }
        return no;
    }
    const rest = std.mem.cutPrefix(u8, path, "/api/v1/") orelse return no;
    if (get) {
        if (eq(rest, "session")) return .session;
        if (eq(rest, "events")) return .events;
        if (eq(rest, "boards")) return .read;
        if (eq(rest, "agents")) return .agents;
    }
    const group = u.before(rest, '/');
    const id = u.after(rest, '/');
    if (u.before(id, '/').len == 0) return .deny;
    const suffix = id[u.before(id, '/').len..];
    if (get) {
        if ((eq(group, "boards") and eq(suffix, "/activity")) or (eq(group, "lists") and eq(suffix, "/cards")) or (eq(group, "cards") and eq(suffix, "/history")) or (eq(group, "history") and eq(suffix, "/description")) or (any(group, "boards cards") and suffix.len == 0)) return .read;
    } else if (eq(verb, "POST")) {
        if (eq(group, "boards") and eq(suffix, "/activity/seen")) return .seen;
        if (eq(group, "lists") and eq(suffix, "/cards")) return .new_card;
        if ((eq(group, "cards") and any(suffix, "/checklists /comments")) or (eq(group, "checklists") and eq(suffix, "/items"))) return .new_other;
        if ((eq(group, "cards") and any(suffix, "/move /archive /restore")) or (eq(group, "history") and eq(suffix, "/restore"))) return .write;
    } else if (suffix.len == 0) {
        if (eq(verb, "PATCH") and any(group, "cards checklists items comments")) return .write;
        if (eq(verb, "DELETE") and any(group, "checklists items comments")) return .write;
    }
    return .deny;
}
pub fn redirect(host: Str, home: Str, also: Str) Str {
    var it = std.mem.tokenizeAny(u8, also, " \t\n");
    if (home.len != 0) while (it.next()) |name| {
        if (std.ascii.eqlIgnoreCase(host, name)) return home;
    };
    return "";
}
pub fn param(q: Str, name: Str) ?Str {
    var it = std.mem.splitScalar(u8, q, '&');
    while (it.next()) |pair| if (eq(u.before(pair, '='), name)) return u.after(pair, '=');
    return null;
}
pub fn target(a: A, path: Str, q: Str) !Str {
    if (q.len == 0) return path;
    const names: Str = if (u.starts(path, "/b/")) "files" else if (std.mem.endsWith(u8, path, "/activity")) "after before unseen" else if (std.mem.endsWith(u8, path, "/history")) "before" else if (std.mem.endsWith(u8, path, "/cards")) "from" else return path;
    var out: u.Buffer = .empty;
    try out.appendSlice(a, path);
    var it = std.mem.tokenizeScalar(u8, names, ' ');
    while (it.next()) |k| if (param(q, k)) |v| {
        try out.append(a, if (out.items.len == path.len) '?' else '&');
        try out.print(a, "{s}={s}", .{ k, v });
    };
    return out.items;
}
fn link(s: Str) bool {
    for ([_]Str{ "//", "www.", "href", "<https:", "<http:", "<mailto:", "<tel:" }) |bad| if (std.ascii.findIgnoreCase(s, bad) != null) return true;
    var words = std.mem.tokenizeAny(u8, s, " \n\t\r\x0c");
    while (words.next()) |word| {
        for (word, 0..) |ch, i| {
            if (ch == '@' and i > 0 and i + 3 < word.len and u.has(word[i + 2 .. word.len - 1], ".")) return true;
        }
    }
    var rest = s;
    while (std.mem.findScalar(u8, rest, ']')) |at| {
        rest = std.mem.trimStart(u8, rest[at + 1 ..], " \r\n\t\x0c");
        if (rest.len > 0 and (rest[0] == ':' or rest[0] == '(')) return true;
    }
    return false;
}
pub const long = "That is too long for the demo.";
pub const full = "The demo board is full. It starts again on the hour.";
fn look(v: std.json.Value, depth: usize) ?Str {
    if (depth > 128) return long;
    switch (v) {
        .string => |s| {
            if ((std.unicode.utf8CountCodepoints(s) catch return long) > 2000) return long;
            if (link(s)) return "Links and email addresses are turned off in the demo.";
        },
        .array => |list| for (list.items) |item| {
            if (item == .integer or item == .float or item == .number_string) return "Lists of numbers are turned off in the demo.";
            if (look(item, depth + 1)) |why| return why;
        },
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |e| {
                if (std.ascii.eqlIgnoreCase(e.key_ptr.*, "replace")) return "Changing pieces of a description is turned off in the demo.";
                if (look(e.value_ptr.*, depth + 1)) |why| return why;
            }
        },
        else => {},
    }
    return null;
}
pub const Body = struct { status: u16 = 200, text: Str = "" };
pub fn inspect(a: A, bytes: Str) !Body {
    if (bytes.len == 0) return .{};
    if (bytes.len > 8192) return .{ .status = 413, .text = long };
    const v = u.parse(a, std.json.Value, bytes) catch return .{ .status = 400, .text = "This isn't JSON." };
    if (look(v, 0)) |why| return .{ .status = 422, .text = why };
    return .{ .text = try u.json(a, v) };
}
pub const Limits = struct {
    cards: usize = 0,
    others: usize = 0,
    text: usize = 0,
    pub fn fits(self: *Limits, r: Route, n: usize) bool {
        if (n > 300) {
            if (self.text + n > 1 << 20) return false;
            self.text += n;
        }
        if (r == .new_card) {
            if (self.cards >= 200) return false;
            self.cards += 1;
        }
        if (r == .new_other) {
            if (self.others >= 1000) return false;
            self.others += 1;
        }
        return true;
    }
};
pub const Rate = struct {
    rate: f64,
    burst: f64,
    left: f64,
    at: i64 = 0,
    pub fn init(rate: f64, burst: f64) Rate {
        return .{ .rate = rate, .burst = burst, .left = burst };
    }
    pub fn take(r: *Rate, t: i64) bool {
        const delta: f64 = @floatFromInt(@max(0, t - r.at));
        r.at = t;
        r.left = @min(r.burst, r.left + delta * r.rate / 1000);
        if (r.left < 1) return false;
        r.left -= 1;
        return true;
    }
};
pub fn price(region: Str) f64 {
    if (any(region, "iad ewr ord dfw lax sjc yyz ams arn cdg fra lhr")) return 0.026e-9;
    if (any(region, "nrt sin syd gru")) return 0.055e-9;
    return 0.17e-9;
}
pub const Traffic = struct {
    const Stats = struct { Month: Str = "", Bytes: usize = 0, Dollars: f64 = 0 };
    a: A,
    path: [:0]const u8,
    max: f64,
    bytes: usize = 0,
    dollars: f64 = 0,
    day: [10]u8 = @splat(0),
    shares: std.array_hash_map.Auto(u64, f64) = .empty,
    pub fn init(a: A, path: [:0]const u8, max: f64) !Traffic {
        var t = Traffic{ .a = a, .path = path, .max = max };
        t.roll(u.now());
        if (try u.read(a, path)) |b| {
            const s = try u.parse(a, Stats, b);
            if (eq(s.Month, t.day[0..7])) {
                t.bytes = s.Bytes;
                t.dollars = if (s.Dollars != 0) s.Dollars else @as(f64, @floatFromInt(s.Bytes)) * price("");
            }
        }
        try t.save(a);
        return t;
    }
    pub fn save(t: *Traffic, a: A) !void {
        t.roll(u.now());
        try u.write(t.path, try u.json(a, Stats{ .Month = t.day[0..7], .Bytes = t.bytes, .Dollars = t.dollars }));
    }
    pub fn roll(t: *Traffic, at: i64) void {
        const d = date(at);
        if (!eq(&t.day, &d)) {
            if (!eq(t.day[0..7], d[0..7])) {
                t.bytes = 0;
                t.dollars = 0;
            }
            t.day = d;
            t.shares.clearRetainingCapacity();
        }
    }
    pub fn over(t: *const Traffic) bool {
        return t.dollars >= t.max;
    }
    pub fn spent(t: *const Traffic, id: u64) bool {
        return (t.shares.get(id) orelse 0) >= t.max / 100;
    }
    pub fn add(t: *Traffic, id: ?u64, bytes: usize, cost: f64) void {
        const amount = @as(f64, @floatFromInt(bytes)) * cost;
        t.bytes += bytes;
        t.dollars += amount;
        if (id) |k| {
            if (t.shares.getPtr(k)) |v| v.* += amount else if (t.shares.count() < 100000) t.shares.put(t.a, k, amount) catch {};
        }
    }
};
