const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const A = u.A;
const Str = u.Str;
const eq = u.eq;
const fmt = u.fmt;
const http = @import("http.zig");
const Request = http.Request;
const Response = http.Response;
const filter = @import("filter.zig");
const cache = @import("cache.zig");
const visit = @import("visitors.zig");
const guests = @import("guests.zig");
const live = @import("live.zig");
const noStore = http.noStore;
const h = http.header;
const Rate = filter.Rate;
const Place = struct {
    reads: Rate = Rate.init(5, 100),
    writes: Rate = Rate.init(1, 20),
    refusals: Rate = Rate.init(0.2, 20),
    live: usize = 0,
    ref: [60]u8 = undefined,
    len: usize = 0,
};
pub const Idle = struct { peer: u32, until: i64 };
pub const App = struct {
    board: @import("boardie.zig").Server,
    guests: guests.Guests,
    people: visit.Visitors,
    used: filter.Traffic,
    visitors: usize,
    home: Str = "",
    also: Str = "",
    uncounted: Str = "",
    limits: filter.Limits = .{},
    writes: Rate = Rate.init(4, 40),
    places: std.array_hash_map.Auto(u64, Place) = .empty,
    live: live.Live = .{},
    kept: cache.Cache = .{},
    idle: std.array_hash_map.Auto(c_int, Idle) = .empty,
    workers: usize = 0,
    asking: usize = 0, // of them, those that talk to Boardie
    ready: bool = true,
    epoch: usize = 0,
    wake: c_int = -1, // ends the wait of the main thread
    lock: u.Lock = .{},

    fn prune(app: *App) void {
        var i = app.places.count();
        while (i > 0) {
            i -= 1;
            if (app.places.values()[i].live == 0) app.places.swapRemoveAt(i);
        }
    }
    fn place(app: *App, k: u64) !*Place {
        if (app.places.getPtr(k)) |p| return p;
        if (app.places.count() > 20000) app.prune();
        try app.places.put(u.gpa, k, .{});
        return app.places.getPtr(k).?;
    }
    /// Boardie stays until everybody who has entered is gone again. Visitors wait outside for a
    /// reset, and nothing that depends on how fast they are happens inside.
    pub fn enter(app: *App) !void {
        const until = u.millis() + 10000;
        while (u.millis() < until) : (_ = c.usleep(5000)) {
            app.lock.lock();
            defer app.lock.unlock();
            if (!app.ready) continue;
            app.asking += 1;
            return;
        }
        return error.Full;
    }
    pub fn exit(app: *App) void {
        app.lock.lock();
        defer app.lock.unlock();
        app.asking -= 1;
    }
    pub fn back(app: *App, a: A) !void {
        app.limits = .{};
        app.prune();
        app.guests.back();
        if (app.live.start != app.live.last) try app.live.again(app, a, app.live.start);
        app.kept.changed();
        app.ready = true;
    }
    pub fn save(app: *App, a: A) !void {
        app.lock.lock();
        defer app.lock.unlock();
        var failed = false;
        app.used.save(a) catch {
            failed = true;
        };
        try app.people.save(a);
        if (failed) return error.Traffic;
    }
};

fn sorry(comptime title: Str, comptime detail: Str) Response {
    return .{ .status = 503, .headers = http.html ++ noStore, .body = "<!doctype html><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><title>Boardie</title><h1>" ++ title ++ "</h1><p>" ++ detail ++ " <a href=\"" ++ filter.source ++ "\">Boardie on GitHub</a></p>" };
}
const again = "/b/DEMO";

/// A request owns its arena, but answers shared with other readers live
/// in the cache until their last user has finished sending.
pub const Visit = struct {
    app: *App,
    a: A,
    fd: c_int = -1,
    key: u64 = 0,
    price: f64 = 0,
    paid: bool = false,
    keep: bool = false,
    stream: bool = false,
    held: ?*cache.Answer = null,
    pieces: ?[]Str = null,

    pub fn deinit(v: *Visit) void {
        if (v.held) |ans| v.app.kept.done(ans);
    }
    fn bill(v: *Visit, n: usize) void {
        v.app.used.add(v.key, n, v.price);
    }
    pub fn handle(v: *Visit, r: Request, peer: u32) !Response {
        const a = v.a;
        const app = v.app;
        const route = filter.route(r.verb, r.path);
        v.keep = r.keep;
        if (route == .health) return .{ .status = 204 };
        const headers = r.headers;
        const host = h(headers, "Host");
        const b = visit.Browser{ .address = try http.address(a, headers, peer), .agent = h(headers, "User-Agent"), .language = h(headers, "Accept-Language"), .region = h(headers, "Fly-Region"), .ours = http.cookie(headers, "uncounted") != null or h(headers, "X-Demo-Check").len > 0 };
        v.key = u.hash(app.guests.secret, &.{b.address});
        v.price = filter.price(b.region);
        const zip = u.has(h(headers, "Accept-Encoding"), "gzip");
        const token = http.cookie(headers, "demo") orelse "";
        const after = std.fmt.parseInt(i64, h(headers, "Last-Event-ID"), 10) catch std.fmt.parseInt(i64, filter.param(r.query, "after") orelse "", 10) catch -1;
        const t = u.millis();
        var guest: ?*guests.Guest = null;
        var remember: Str = "";
        var body: Str = "";
        var change = false;
        {
            app.lock.lock();
            defer app.lock.unlock();
            app.used.roll(u.now());
            if (app.used.over()) return sorry("The demo is closed until next month", "It has used up its traffic for this month.");
            var p = try app.place(v.key);
            const spent = app.used.spent(v.key);
            if (spent or !p.reads.take(t)) {
                v.keep = false;
                if (!p.refusals.take(t)) {
                    if (!spent) v.bill(100);
                    return error.Abort;
                }
                v.bill(500);
                v.paid = true;
                if (!spent) return Response.problem(a, 429, "Too many requests. Wait a moment and try again.");
                if (u.starts(r.path, "/b/")) return sorry("That was a lot for one day", "The demo sent as much to your address as it can in a day. It is open again tomorrow.");
                return Response.problem(a, 429, "The demo sent as much to your address as it can in a day.");
            }
            v.bill(500);
            v.paid = true;
            const to = filter.redirect(host, app.home, app.also);
            if (to.len != 0) return Response.redirect(a, to);
            if (app.uncounted.len != 0 and r.path.len > 0 and eq(r.path[1..], app.uncounted)) {
                return .{ .headers = try fmt(a, http.html ++ noStore ++ "Referrer-Policy: no-referrer\r\nSet-Cookie: uncounted=1; Path=/; Max-Age=34560000; HttpOnly; SameSite=Lax{s}\r\n", .{guests.secure(headers)}), .body = "<!doctype html><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><title>Boardie</title><h1>You’re not counted</h1><p>The demo leaves out your visits with this browser for the next 400 days. <a href=\"/b/DEMO\">Open the demo</a></p>" };
            }
            switch (route) {
                .health, .seen => return .{ .status = 204 },
                .agents => return .{ .headers = "Content-Type: application/json\r\n", .body = "[]" },
                .redirect => return Response.redirect(a, again),
                .robots => return .{ .headers = "Content-Type: text/plain; charset=utf-8\r\n", .body = "User-agent: *\nDisallow: /\n" },
                .style => return .{ .headers = "Content-Type: text/css; charset=utf-8\r\nCache-Control: public, max-age=3600\r\n", .body = @embedFile("demo.css") },
                .script => return .{ .headers = "Content-Type: text/javascript; charset=utf-8\r\nCache-Control: public, max-age=3600\r\n", .body = @embedFile("demo.js") },
                .source => return Response.redirect(a, filter.source),
                .deny => return Response.problem(a, 403, "This is turned off in the demo."),
                .events => {
                    // A freshly rendered page may be one event ahead of the stream.
                    const end = t + 300;
                    while (after > app.live.last and u.millis() < end) {
                        app.lock.unlock();
                        defer app.lock.lock();
                        _ = c.usleep(5000);
                    }
                    p = try app.place(v.key); // it can have moved
                    if (p.live >= 10 or app.live.followers.count() >= app.visitors) return Response.problem(a, 429, "The demo is full right now.");
                    const g = try app.guests.who(u.gpa, b, token, false);
                    const person = try app.people.came(b, p.ref[0..p.len], u.now());
                    errdefer app.people.left(person, u.now());
                    try app.live.join(app, a, .{ .fd = v.fd, .zip = zip, .place = v.key, .cost = v.price, .guest = g, .visitor = person }, after);
                    p.live += 1;
                    g.open += 1;
                    v.stream = true;
                    return .{};
                },
                .page, .session => {
                    if (route == .page) {
                        var buf: [60]u8 = undefined;
                        const ref = visit.site(h(headers, "Referer"), host, &buf);
                        p.len = ref.len;
                        @memcpy(p.ref[0..ref.len], ref);
                        if (app.live.followers.count() >= app.visitors) return sorry("The demo is full right now", "Try again in a few minutes.");
                    }
                    if (!eq(r.verb, "HEAD")) {
                        guest = try app.guests.who(u.gpa, b, token, route == .page);
                        if (route == .page) remember = try guest.?.remember(a, headers);
                    }
                },
                .write, .new_card, .new_other => {
                    if (!p.writes.take(t) or !app.writes.take(t)) return Response.problem(a, 429, "Too many changes at once. Wait a moment and try again.");
                    change = true;
                },
                .read => {},
            }
        }
        if (change) {
            const text = r.load(a) catch |err| return if (err == error.TooLarge) Response.problem(a, 413, filter.long) else error.Abort;
            const check = try filter.inspect(a, text);
            if (check.status != 200) return Response.problem(a, check.status, check.text);
            body = check.text;
        }
        try app.enter();
        defer app.exit();
        if (change) {
            app.lock.lock();
            defer app.lock.unlock();
            if (!app.limits.fits(route, body.len)) return Response.problem(a, 409, filter.full);
            try app.people.wrote(b, u.now());
            guest = try app.guests.who(u.gpa, b, token, false);
        }
        // No lock on visitor state during a round trip to Boardie.
        const target = try filter.target(a, r.path, r.query);
        const personal = route == .page or route == .session;
        const encoding: Str = if (personal) "identity" else if (u.has(h(headers, "Accept-Encoding"), "br")) "br" else if (zip) "gzip" else "identity";
        if (!u.any(r.verb, "HEAD GET")) {
            const g = guest.?;
            app.board.join(a, g) catch return .{ .status = 503 };
            defer app.kept.changed();
            const req = http.Ask{ .verb = r.verb, .auth = g.auth, .path = target, .body = body, .kind = h(headers, "Content-Type"), .encoding = encoding };
            var result = try req.call(a);
            result.headers = try http.safeHeaders(a, result.headers, false);
            return result;
        }
        const key = try fmt(a, "{s} {s} {s}", .{ encoding, target, if (route == .page) host else "" });
        const loader = cache.Loader{ .req = .{ .path = target, .auth = app.board.reader, .encoding = encoding }, .personal = personal, .page = route == .page, .host = host, .everybody = app.board.everybody };
        const answer = try app.kept.get(key, u.starts(r.path, "/assets/"), loader);
        v.held = answer;
        if (personal) {
            var result = answer.response;
            if (guest) |g| v.pieces = try cache.personalize(a, answer.pieces, g, zip);
            result.headers = try fmt(a, "{s}{s}" ++ noStore ++ "Vary: Accept-Encoding, Cookie\r\n{s}", .{ result.headers, remember, if (zip and guest != null) "Content-Encoding: gzip\r\n" else "" });
            return result;
        }
        return answer.conditional(h(headers, "If-None-Match"));
    }
    fn write(v: *Visit, resp: Response, head: bool) !void {
        var length = resp.body.len;
        if (v.pieces) |parts| {
            length = 0;
            for (parts) |p| length += p.len;
        }
        const until = u.millis() + 15000;
        try http.sendBy(v.fd, try resp.wire(v.a, v.keep, length), until);
        if (head) return;
        if (v.paid) {
            v.app.lock.lock();
            defer v.app.lock.unlock();
            if (v.app.used.over()) return error.Closed;
            // Before it goes, or whoever leaves just before the end would get it for free.
            v.bill(length);
        }
        if (v.pieces) |parts| {
            for (parts) |p| try http.sendBy(v.fd, p, until);
        } else try http.sendBy(v.fd, resp.body, until);
    }
};
pub fn serve(app: *App, fd: c_int, peer: u32) void {
    var owned = true;
    defer {
        app.lock.lock();
        defer app.lock.unlock();
        app.workers -= 1;
        if (owned) http.close(fd);
    }
    var arena = std.heap.ArenaAllocator.init(u.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var input = http.Input{ .fd = fd };
    var v = Visit{ .a = a, .fd = fd, .app = app };
    defer v.deinit();
    const req = Request.read(&input, a) catch return;
    const resp = v.handle(req, peer) catch |err| switch (err) {
        error.Abort, error.Disconnected => return,
        error.Full => Response{ .status = 503 },
        else => Response{ .status = 502 },
    };
    if (v.stream) {
        owned = false;
        return;
    }
    if (input.at != input.end) v.keep = false;
    v.write(resp, eq(req.verb, "HEAD")) catch return;
    if (req.rest != null) http.drain(fd);
    if (v.keep) {
        app.lock.lock();
        defer app.lock.unlock();
        tryIdle(app, fd, peer) catch return;
        owned = false;
        // Or what this visitor asks next would wait until something else happens.
        const one: u64 = 1;
        if (app.wake >= 0) _ = c.write(app.wake, &one, 8);
    }
}
pub fn tryIdle(app: *App, fd: c_int, peer: u32) !void {
    if (app.idle.count() >= 20000) return error.Full;
    try app.idle.put(u.gpa, fd, .{ .peer = peer, .until = u.millis() + 60000 });
}
