//! Boardie sends events down one connection. Store both encodings once,
//! then offer them to every socket without ever waiting for a reader.
const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const http = @import("http.zig");
const cache = @import("cache.zig");
const filter = @import("filter.zig");
const A = u.A;
const Str = u.Str;
const gpa = u.gpa;
const fmt = u.fmt;
const Guest = @import("guests.zig").Guest;
const Visitors = @import("visitors.zig").Visitors;

pub const Follower = struct {
    fd: c_int,
    guest: *Guest,
    visitor: ?u64,
    place: u64,
    zip: bool,
    cost: f64,
    fn send(f: Follower, bytes: Str) bool {
        return c.send(f.fd, bytes.ptr, bytes.len, c.MSG_DONTWAIT | c.MSG_NOSIGNAL) == bytes.len;
    }
};
fn chunk(a: A, text: Str) !Str {
    return fmt(a, "{x}\r\n{s}\r\n", .{ text.len, text });
}
pub const News = struct {
    seq: i64,
    plain: Str,
    zip: Str,
    pub fn init(a: A, seq: i64, text: Str) !News {
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const plain = try chunk(a, text);
        errdefer a.free(plain);
        return .{ .seq = seq, .plain = plain, .zip = try chunk(a, try cache.compressed(scratch.allocator(), text, 9)) };
    }
    pub fn pick(n: News, zip: bool) Str {
        return if (zip) n.zip else n.plain;
    }
    fn free(n: News) void {
        gpa.free(n.plain);
        gpa.free(n.zip);
    }
};
fn reset(a: A, seq: i64) !News {
    return News.init(a, seq, try fmt(a, "event: reset\ndata: {{\"seq\":{d}}}\n\n", .{seq}));
}

pub const Live = struct {
    start: i64 = -1,
    last: i64 = -1,
    version: Str = "",
    said: i64 = 0,
    recent: std.ArrayList(News) = .empty,
    waiting: u.Buffer = .empty,
    followers: std.array_hash_map.Auto(c_int, Follower) = .empty,

    pub fn leave(l: *Live, app: anytype, fd: c_int) void {
        const removed = l.followers.fetchSwapRemove(fd) orelse return;
        const f = removed.value;
        http.close(fd);
        f.guest.open -= 1;
        app.guests.clock += 1;
        f.guest.seen = app.guests.clock;
        app.places.getPtr(f.place).?.live -= 1;
        app.people.left(f.visitor, u.now());
    }
    pub fn tell(l: *Live, app: anytype, n: News) void {
        l.said = u.millis();
        var i = l.followers.count();
        while (i > 0) {
            i -= 1;
            const f = l.followers.values()[i];
            const bytes = n.pick(f.zip);
            app.used.add(null, bytes.len + 80, f.cost);
            if (!f.send(bytes)) l.leave(app, f.fd);
        }
    }
    pub fn tick(l: *Live, app: anytype, a: A) !void {
        if (app.used.over()) {
            while (l.followers.count() > 0) l.leave(app, l.followers.keys()[0]);
        } else if (u.millis() - l.said >= 15000) {
            l.tell(app, try News.init(a, 0, "event: ping\ndata: {}\n\n"));
        }
    }
    pub fn first(l: *const Live, a: A, after: i64, zip: bool) !Str {
        var b: u.Buffer = .empty;
        try b.appendSlice(a, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n" ++ http.noStore ++ http.robots ++
            "X-Accel-Buffering: no\r\nX-Content-Type-Options: nosniff\r\nVary: Accept-Encoding\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n");
        if (zip) try b.appendSlice(a, "Content-Encoding: gzip\r\n");
        try b.appendSlice(a, "\r\n");
        if (zip) try b.appendSlice(a, try chunk(a, cache.gzip));
        const hi = try News.init(a, 0, try fmt(a, "event: ping\ndata: {{\"seq\":{d},\"version\":{s}}}\n\n", .{ l.last, try u.json(a, l.version) }));
        try b.appendSlice(a, hi.pick(zip));
        if (after < 0) return b.items;
        const oldest = if (l.recent.items.len >= 500) l.recent.items[0].seq - 1 else l.start;
        var size: usize = 0;
        for (l.recent.items) |n| if (n.seq > after) {
            size += n.pick(zip).len;
        };
        if (after > l.last or after < oldest or size > 64 << 10) {
            try b.appendSlice(a, (try reset(a, l.last)).pick(zip));
        } else {
            for (l.recent.items) |n| if (n.seq > after) try b.appendSlice(a, n.pick(zip));
        }
        return b.items;
    }
    pub fn join(l: *Live, app: anytype, a: A, f: Follower, after: i64) !void {
        const bytes = try l.first(a, after, f.zip);
        try l.followers.put(gpa, f.fd, f);
        app.used.add(f.place, bytes.len, f.cost);
        if (!f.send(bytes)) {
            _ = l.followers.swapRemove(f.fd);
            return error.Disconnected;
        }
    }
    pub fn again(l: *Live, app: anytype, a: A, seq: i64) !void {
        app.kept.changed();
        l.last = seq;
        for (l.recent.items) |n| n.free();
        l.recent.clearRetainingCapacity();
        l.waiting.clearRetainingCapacity();
        l.tell(app, try reset(a, seq));
    }
    pub fn event(l: *Live, app: anytype, a: A, text: Str) !void {
        var kind: Str = "";
        var seq: i64 = 0;
        var data: Str = "";
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const k = u.before(line, ':');
            const v = u.trim(u.after(line, ':'));
            if (u.eq(k, "event")) kind = v;
            if (u.eq(k, "id")) seq = std.fmt.parseInt(i64, v, 10) catch 0;
            if (u.eq(k, "data")) data = v;
        }
        if (u.eq(kind, "ping")) {
            const hello = u.parse(a, struct { seq: i64, version: Str }, data) catch return;
            if (hello.version.len == 0) return;
            if (!u.eq(l.version, hello.version)) {
                const version = try gpa.dupe(u8, hello.version);
                gpa.free(l.version);
                l.version = version;
            }
            if (l.last < 0) {
                l.start = hello.seq;
                l.last = hello.seq;
            }
        } else if (u.eq(kind, "reset")) {
            const r = try u.parse(a, struct { seq: i64 }, data);
            try l.again(app, a, r.seq);
        } else if (u.eq(kind, "change")) {
            app.kept.changed();
            const item = try u.parse(a, struct { type: Str = "" }, data);
            if (u.eq(item.type, "board.shared")) {
                try l.waiting.appendSlice(gpa, text);
                l.last = seq;
                return;
            }
            const n = try News.init(gpa, seq, try std.mem.concat(a, u8, &.{ l.waiting.items, text }));
            errdefer n.free();
            try l.recent.append(gpa, n);
            l.last = seq;
            l.waiting.clearRetainingCapacity();
            if (l.recent.items.len > 1000) {
                const at = l.recent.items.len - 500;
                for (l.recent.items[0..at]) |old| old.free();
                std.mem.copyForwards(News, l.recent.items[0..500], l.recent.items[at..]);
                l.recent.items.len = 500;
            }
            l.tell(app, n);
        }
    }
};
fn follow(app: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    app.lock.lock();
    const epoch = app.epoch;
    const last = app.live.last;
    const ready = app.ready;
    app.lock.unlock();
    if (!ready) return;
    const ask = http.Ask{ .path = try fmt(a, "/api/v1/events?after={d}", .{last}), .auth = app.board.reader };
    var input: http.Input = undefined;
    const r = try ask.open(a, &input);
    defer http.close(input.fd);
    if (r.status != 200) return error.Events;
    while (true) {
        _ = arena.reset(.retain_capacity);
        const text = try input.event(a);
        app.lock.lock();
        defer app.lock.unlock();
        if (app.epoch != epoch or !app.ready) return;
        try app.live.event(app, a, text);
    }
}
pub fn run(app: anytype) void {
    while (true) {
        follow(app) catch |err| if (err != error.Eof) std.log.warn("following the board failed: {t}", .{err});
        _ = c.usleep(10000);
    }
}
