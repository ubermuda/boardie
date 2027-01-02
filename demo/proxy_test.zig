//! Use a loopback Boardie double that records what crossed the proxy.
const std = @import("std");
const u = @import("common.zig");
const http = @import("http.zig");
const proxy = @import("app.zig");
const filter = @import("filter.zig");
const cache = @import("cache.zig");
const guests = @import("guests.zig");
const live = @import("live.zig");
const c = u.c;
const Str = u.Str;
const A = u.A;
const expect = std.testing.expect;
const equal = std.testing.expectEqualStrings;
const gpa = u.gpa;
const hi = "event: ping\ndata: {\"seq\":10,\"version\":\"1.2.3\"}\n\n";
const Mock = struct {
    fd: c_int,
    thread: std.Thread = undefined,
    calls: usize = 0,
    joined: usize = 0,
    path: Str = "",
    headers: Str = "",
    verb: Str = "",
    body: Str = "",
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(gpa),
    done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    mutex: u.Lock = .{},

    fn serve(mock: *Mock) void {
        while (!mock.done.load(.monotonic)) {
            var p = c.struct_pollfd{ .fd = mock.fd, .events = c.POLLIN };
            if (c.poll(&p, 1, 10) <= 0) continue;
            const fd = c.accept4(mock.fd, null, null, c.SOCK_CLOEXEC);
            if (fd < 0) continue;
            defer http.close(fd);
            mock.mutex.lock();
            defer mock.mutex.unlock();
            const a = mock.arena.allocator();
            var input = http.Input{ .fd = fd };
            const req = http.Request.read(&input, a) catch continue;
            mock.calls += 1;
            mock.verb = req.verb;
            mock.path = if (req.query.len == 0) req.path else u.fmt(a, "{s}?{s}", .{ req.path, req.query }) catch unreachable;
            mock.headers = req.headers;
            mock.body = req.load(a) catch continue;
            if (u.eq(req.verb, "PUT")) mock.joined += 1;
            const text = "<head><meta property=\"og:image\" content=\"http://" ++ http.inside ++ "/icon-maskable-512.png\"></head><body>{\"person\":{\"name\":\"Boardie\"}}</body>";
            const response = http.Response{ .headers = "Content-Type: text/html\r\nETag: \"a\"\r\nSet-Cookie: private=1\r\n", .body = text };
            http.send(fd, response.wire(a, false, text.len) catch unreachable) catch continue;
            http.send(fd, text) catch continue;
        }
    }
    fn start(mock: *Mock) !void {
        mock.* = .{ .fd = try http.listen(http.inside) };
        mock.thread = try std.Thread.spawn(.{}, serve, .{mock});
    }
    fn stop(mock: *Mock) void {
        mock.done.store(true, .monotonic);
        mock.thread.join();
        http.close(mock.fd);
        mock.arena.deinit();
    }
};

const test_guests = [_]guests.Guest{
    .{ .name = "Bird 1", .auth = "Cookie: session=1\r\n", .id = "id1", .me = "{\"name\":\"Bird 1\"}" },
    .{ .name = "Bird 2", .auth = "Cookie: session=2\r\n", .id = "id2", .me = "{\"name\":\"Bird 2\"}" },
    .{ .name = "Bird 3", .auth = "Cookie: session=3\r\n", .id = "id3", .me = "{\"name\":\"Bird 3\"}" },
};
const Fixture = struct {
    arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(gpa),
    app: proxy.App = undefined,
    all: [3]guests.Guest = test_guests,
    fn init(f: *Fixture) void {
        f.app = .{
            .board = .{ .dir = "", .code = "DEMO", .reader = "Authorization: Bearer visitors\r\n", .everybody = "{\"name\":\"Boardie\"}" },
            .guests = .init(&f.all),
            .people = .{ .a = f.arena.allocator() },
            .visitors = 10,
            .used = .{ .a = f.arena.allocator(), .path = "", .max = filter.price("") * 1e9 },
        };
    }
    fn deinit(f: *Fixture) void {
        const app = &f.app;
        while (app.live.followers.count() > 0) app.live.leave(app, app.live.followers.keys()[0]);
        app.live.followers.deinit(gpa);
        for (app.live.recent.items) |n| {
            gpa.free(n.plain);
            gpa.free(n.zip);
        }
        app.live.recent.deinit(gpa);
        app.live.waiting.deinit(gpa);
        gpa.free(app.live.version);
        app.kept.changed();
        app.kept.answers.deinit(gpa);
        app.guests.browsers.deinit(gpa);
        app.places.deinit(gpa);
        app.idle.deinit(gpa);
        f.arena.deinit();
    }
    fn ask(f: *Fixture, verb: Str, uri: Str, body: Str, headers: Str) !http.Response {
        const a = f.arena.allocator();
        var v = proxy.Visit{ .a = a, .app = &f.app };
        defer v.deinit();
        var r = try v.handle(.{ .verb = verb, .path = u.before(uri, '?'), .query = u.after(uri, '?'), .body = body, .headers = headers }, 0);
        r.headers = try a.dupe(u8, r.headers);
        if (v.pieces) |parts| {
            r.body = try std.mem.concat(a, u8, parts);
            if (u.eq(http.header(r.headers, "Content-Encoding"), "gzip")) r.body = try unpack(a, r.body, true);
        } else r.body = try a.dupe(u8, r.body);
        return r;
    }
    fn get(f: *Fixture, uri: Str) !http.Response {
        return f.ask("GET", uri, "", "Host: example.com\r\n");
    }
};
fn unpack(a: A, bytes: Str, complete: bool) !Str {
    var z: c.z_stream = .{};
    if (c.inflateInit2_(&z, 31, c.zlibVersion(), @sizeOf(c.z_stream)) != c.Z_OK) return error.Inflate;
    defer _ = c.inflateEnd(&z);
    const result = try a.alloc(u8, 128 << 10);
    z.next_in = @constCast(bytes.ptr);
    z.avail_in = @intCast(bytes.len);
    z.next_out = result.ptr;
    z.avail_out = @intCast(result.len);
    const status = c.inflate(&z, c.Z_SYNC_FLUSH);
    if ((complete and status != c.Z_STREAM_END) or (!complete and status != c.Z_OK)) return error.Inflate;
    return result[0..z.total_out];
}
test "Only cards can change. No people or agent management" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const Call = struct { Str, Str, u16 };
    const cases = [_]Call{
        .{ "GET", "/b/DEMO", 200 },
        .{ "HEAD", "/b/DEMO", 200 },
        .{ "GET", "/b/DEMO/my-week", 200 },
        .{ "GET", "/b/DEMO/my/week", 302 },
        .{ "POST", "/api/v1/boards/DEMO/views", 403 },
        .{ "GET", "/api/v1/boards/DEMO", 200 },
        .{ "POST", "/api/v1/lists/1/cards", 200 },
        .{ "POST", "/api/v1/cards/1/move", 200 },
        .{ "PATCH", "/api/v1/cards/1", 200 },
        .{ "GET", "/icon-maskable-512.png", 200 },
        .{ "GET", "/licenses.txt", 200 },
        .{ "GET", "/favicon.png", 200 },
        .{ "GET", "/", 302 },
        .{ "GET", "/DEMO", 302 },
        .{ "GET", "/settings", 302 },
        .{ "GET", "/setup", 302 },
        .{ "POST", "/api/v1/agents", 403 },
        .{ "POST", "/api/v1/setup", 403 },
        .{ "PATCH", "/api/v1/agents/1", 403 },
        .{ "DELETE", "/api/v1/agents/1", 403 },
        .{ "POST", "/api/v1/password", 403 },
        .{ "POST", "/api/v1/password/forgot", 403 },
        .{ "POST", "/api/v1/password/reset", 403 },
        .{ "POST", "/api/v1/session", 403 },
        .{ "PATCH", "/api/v1/settings/sign-in", 403 },
        .{ "POST", "/api/v1/boards", 403 },
        .{ "PATCH", "/api/v1/boards/DEMO", 403 },
        .{ "DELETE", "/api/v1/boards/DEMO", 403 },
        .{ "POST", "/api/v1/boards/DEMO/lists", 403 },
        .{ "PATCH", "/api/v1/lists/1", 403 },
        .{ "POST", "/api/v1/cards/1/attachments", 403 },
        .{ "DELETE", "/api/v1/cards/1", 403 },
        .{ "GET", "/api/v1/cards", 403 },
        .{ "PATCH", "/api/v1/cards", 403 },
        .{ "PATCH", "/api/v1/cards/", 403 },
        .{ "GET", "/api/v1/boards/../agents", 403 },
        .{ "POST", "/mcp", 403 },
        .{ "POST", "/oauth/register", 403 },
        .{ "GET", "/api/v1/people", 403 },
        .{ "PATCH", "/api/v1/me", 403 },
        .{ "PUT", "/api/v1/me/picture", 403 },
        .{ "POST", "/api/v1/me/picture/gravatar", 403 },
        .{ "POST", "/api/v1/invites", 403 },
        .{ "POST", "/api/v1/invites/1/join", 403 },
        .{ "PUT", "/api/v1/boards/1/people/2", 403 },
        .{ "GET", "/api/v1/people/1/picture/2", 403 },
        .{ "DELETE", "/api/v1/session", 403 },
        .{ "GET", "/api/v1/me/export", 403 },
        .{ "GET", "/api/v1/me/leaving", 403 },
        .{ "POST", "/api/v1/me/delete", 403 },
    };
    for (cases) |item| {
        const before = m.calls;
        const resp = try f.ask(item[0], item[1], "{\"title\":\"Fine\"}", "");
        try std.testing.expectEqual(item[2], resp.status);
        if (resp.status == 200) {
            try expect(m.calls > before);
            if (u.any(item[0], "GET HEAD")) {
                try equal("Bearer visitors", http.header(m.headers, "Authorization"));
            } else try expect(u.starts(http.header(m.headers, "Cookie"), "session="));
        } else try expect(m.calls == before);
        f.app.kept.changed();
    }
    const before = m.calls;
    const agents = try f.get("/api/v1/agents");
    try expect(agents.status == 200 and m.calls == before);
    try equal("[]", agents.body);
}
test "Number lists and pieces of descriptions never reach Boardie" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    for ([_]Str{ "{\"title\":[104,116,116,112]}", "{\"title\":[\"a\",1]}", "{\"a\":{\"text\":[[1]]}}" }) |body| try expect((try f.ask("POST", "/api/v1/lists/1/cards", body, "")).status == 422);
    for ([_]Str{ "replace", "Replace" }) |name| {
        const body = try u.fmt(f.arena.allocator(), "{{\"{s}\":[{{\"old\":\"a\",\"new\":\"b\"}}]}}", .{name});
        try expect((try f.ask("PATCH", "/api/v1/cards/1", body, "")).status == 422);
    }
    try expect(m.calls == 0);
    _ = try f.get("/api/v1/boards/DEMO?include=descriptions,comments");
    try equal("/api/v1/boards/DEMO", m.path);
}
test "Links, email, and the maximum number of characters" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const a = f.arena.allocator();
    const Case = struct { Str, u16 };
    for ([_]Case{
        .{ "Buy 1/2 a bag: \"soil\"", 200 }, .{ "https://example.com", 422 },    .{ "www.example.com", 422 },
        .{ "[here](x)", 422 },               .{ "[here]: x", 422 },              .{ "<a href=x>", 422 },
        .{ "me@example.com", 422 },          .{ "<http:example.com>", 422 },     .{ "<HTTPS:example.com>", 422 },
        .{ "<mailto:me>", 422 },             .{ "<tel:123>", 422 },              .{ "[here](http:example.com)", 422 },
        .{ "Hotel: book by 10:30", 200 },
        .{ try repeat(a, "é", 2000), 200 },
        .{ try repeat(a, "a", 2001), 422 },  .{ try repeat(a, "a", 9000), 413 },
    }) |item| {
        const result = try f.ask("PATCH", "/api/v1/cards/1", try u.json(a, .{ .title = item[0] }), "");
        try std.testing.expectEqual(item[1], result.status);
    }
    try expect((try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"h\\u0074tp:\\/\\/example.com\"}", "")).status == 422);
}
fn repeat(a: A, s: Str, n: usize) !Str {
    const buf = try a.alloc(u8, s.len * n);
    for (0..n) |i| @memcpy(buf[i * s.len ..][0..s.len], s);
    return buf;
}

test "Each browser's own copy and only known queries" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    for ([_]Str{ "If-None-Match: W/\"a\"\r\n", "", "If-None-Match: \"b\"\r\n" }, 0..) |heads, i| {
        try expect((try f.ask("GET", "/icon.svg", "", heads)).status == @as(u16, if (i == 0) 304 else 200));
        try expect(m.calls == 1 and http.header(m.headers, "If-None-Match").len == 0);
    }
    _ = try f.get("/api/v1/cards/1?a=1");
    _ = try f.get("/api/v1/cards/1?a=2");
    try expect(m.calls == 2);
    _ = try f.get("/b/DEMO");
    _ = try f.get("/b/DEMO?files=own&a=1");
    try equal("/b/DEMO?files=own", m.path);
    try equal("Bearer visitors", http.header(m.headers, "Authorization"));
    _ = try f.get("/api/v1/boards/DEMO/activity?a=1&before=5");
    try equal("/api/v1/boards/DEMO/activity?before=5", m.path);
}
const Large = struct {
    size: usize,
    pub fn load(l: Large, store: *cache.Cache, answer: *cache.Answer) !void {
        for (0..l.size / 1024) |_| try store.room(answer, 1024);
    }
};
test "Answers being sent still take room" {
    var store = cache.Cache{};
    defer store.answers.deinit(gpa);
    try std.testing.expectError(error.Full, store.get("/huge", false, Large{ .size = 2 * cache.large }));
    var slow: [3]*cache.Answer = undefined;
    for (&slow) |*ans| {
        ans.* = try store.get("/slow", false, Large{ .size = 2 << 20 });
        store.changed();
    }
    const big = Large{ .size = cache.large / 2 };
    try std.testing.expectError(error.Full, store.get("/large", false, big));
    store.done(try store.get("/small", false, Large{ .size = 100 << 10 }));
    for (slow) |ans| store.done(ans);
    store.done(try store.get("/large", false, big));
    store.changed();
    try expect(store.held == 0);
}
test "Write bursts, open pages, and monthly traffic are limited" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    var ok: usize = 0;
    for (0..40) |_| {
        const r = try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"Fine\"}", "");
        if (r.status == 200) ok += 1 else try expect(r.status == 429);
    }
    try expect(ok >= 20 and ok <= 22);
    f.app.visitors = 1;
    var pair = try sockets();
    defer http.close(pair[1]);
    try subscribe(&f, pair[0], "", "");
    var another = proxy.Visit{ .app = &f.app, .a = f.arena.allocator() };
    try expect((try another.handle(.{ .verb = "GET", .path = "/api/v1/events" }, 1)).status == 429);
    const page = try f.get("/b/DEMO");
    try expect(page.status == 503 and u.has(page.body, "full"));
    f.app.live.leave(&f.app, pair[0]);
    pair[0] = -1;
    f.app.used = .{ .a = f.arena.allocator(), .path = "", .max = filter.price("") * 500 };
    _ = try f.get("/b/DEMO");
    const calls = m.calls;
    try expect((try f.get("/b/DEMO")).status == 503 and m.calls == calls);
}
test "One address cannot use up the month" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    f.app.used.max = filter.price("") * 1e6;
    const from = "Fly-Client-IP: 203.0.113.1\r\n";
    var n: usize = 0;
    while (n < 50) : (n += 1) if ((try f.ask("GET", "/b/DEMO", "", from)).status != 200) break;
    try expect(n > 0 and n <= 20);
    const before = m.calls;
    var v = proxy.Visit{ .app = &f.app, .a = f.arena.allocator() };
    const r = try v.handle(.{ .verb = "GET", .path = "/b/DEMO", .headers = from, .keep = true }, 0);
    try expect(r.status == 503 and u.has(r.body, "tomorrow") and !v.keep and before == m.calls);
    try expect((try f.ask("GET", "/api/v1/session", "", from)).status == 429);
    try expect((try f.ask("GET", "/b/DEMO", "", "Fly-Client-IP: 203.0.113.2\r\n")).status == 200);
    const bytes = f.app.used.bytes;
    var ended: usize = 0;
    for (0..100) |_| {
        _ = f.ask("GET", "/b/DEMO", "", from) catch |err| {
            if (err != error.Abort) return err;
            ended += 1;
            continue;
        };
    }
    try expect(ended >= 75 and f.app.used.bytes - bytes <= 40000);
    f.app.used.day = @splat(0);
    try expect((try f.ask("GET", "/api/v1/session", "", from)).status == 200);
    try expect(filter.price("") == 0.17e-9 and filter.price("fra") == 0.026e-9);
}
test "Long texts stop at one megabyte, small ones still fit" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const a = f.arena.allocator();
    f.app.writes = filter.Rate.init(1000, 1000);
    const body = try u.json(a, .{ .text = try repeat(a, "é", 2000) });
    for (0..300) |i| {
        const headers = try u.fmt(a, "Fly-Client-IP: 10.0.{d}.1\r\n", .{i});
        const r = try f.ask("PATCH", "/api/v1/comments/1", body, headers);
        try expect(r.status == @as(u16, if (i < (1 << 20) / body.len) 200 else 409));
    }
    try expect((try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"Short\"}", "")).status == 200);
    try f.app.back(a);
    try expect((try f.ask("PATCH", "/api/v1/comments/1", body, "")).status == 200);
    for (0..201) |i| try expect(f.app.limits.fits(.new_card, 1) == (i < 200));
    for (0..1001) |i| try expect(f.app.limits.fits(.new_other, 1) == (i < 1000));
}
test "Other names lead to the demo. Only the secret address leaves out a browser" {
    var f = Fixture{};
    f.init();
    defer f.deinit();
    f.app.home = "https://demo.example/b/DEMO";
    f.app.also = "example.net www.example.net";
    for ([_]Str{ "example.net", "WWW.example.net", "demo.example", "example.net.example" }, 0..) |host, i| {
        const r = try f.ask("GET", "/", "", try u.fmt(f.arena.allocator(), "Host: {s}\r\n", .{host}));
        try expect(r.status == 302 and http.header(r.headers, "Set-Cookie").len == 0);
        try equal(if (i < 2) f.app.home else "/b/DEMO", http.header(r.headers, "Location"));
    }
    f.app.uncounted = "a-long-word";
    try expect(http.header((try f.get("/another-word")).headers, "Set-Cookie").len == 0);
    const r = try f.get("/a-long-word");
    try expect(r.status == 200 and u.has(r.headers, "uncounted=1"));
    const mine = visitBrowser(true);
    try expect(try f.app.people.came(mine, "", 0) == null and f.app.people.days.items.len == 0);
    _ = try f.app.people.came(visitBrowser(false), "", 0);
    try f.app.people.wrote(mine, 0);
    try expect(f.app.people.days.items[0].Visitors == 1 and f.app.people.days.items[0].Wrote == 0);
}
fn visitBrowser(ours: bool) @import("visitors.zig").Browser {
    return .{ .address = "192.0.2.1", .ours = ours };
}
fn nameIn(page: Str) Str {
    const mark = "</span><b>";
    const at = std.mem.find(u8, page, mark) orelse return "";
    return u.before(page[at + mark.len ..], '<');
}
fn remember(a: A, r: http.Response) !Str {
    const cookie = u.before(http.header(r.headers, "Set-Cookie"), ';');
    try expect(u.starts(cookie, "demo="));
    return u.fmt(a, "Cookie: {s}\r\n", .{cookie});
}
test "Every page is a demo with the right name, both plain and compressed" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const a = f.arena.allocator();
    const zip = "Host: example.com\r\nAccept-Encoding: gzip\r\n";
    const first = try f.ask("GET", "/b/DEMO", "", zip);
    const one = try remember(a, first);
    const name = nameIn(first.body);
    try expect(name.len > 0 and u.has(first.body, try u.fmt(a, "{{\"person\":{{\"name\":\"{s}\"}}}}", .{name})) and !u.has(first.body, "\x00"));
    for ([_]Str{ "/demo.css", "/demo.js", filter.source, "content=\"https://example.com/icon-maskable-512.png\"" }) |part| try expect(u.has(first.body, part));
    try expect(!u.has(first.headers, "private") and u.has(try first.wire(a, false, first.body.len), "noindex"));
    _ = try f.ask("GET", filter.session, "", try std.mem.concat(a, u8, &.{ zip, one }));
    const plain = try f.ask("GET", "/b/DEMO", "", try std.mem.concat(a, u8, &.{ "Host: example.com\r\n", one }));
    try equal(first.body, plain.body);
    const second = try f.ask("GET", "/b/DEMO", "", zip);
    try expect(!u.eq(name, nameIn(second.body)));
    _ = try f.ask("GET", filter.session, "", try std.mem.concat(a, u8, &.{ zip, try remember(a, second) }));
    const third = try f.ask("GET", "/b/DEMO", "", zip);
    try expect(u.has((try f.get(filter.session)).body, nameIn(third.body)));
    const fake = try u.fmt(a, "Cookie: session=stolen; {s}Authorization: Bearer made up\r\nX-Forwarded-For: 192.0.2.1\r\n", .{u.after(one, ' ')});
    _ = try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"Fine\"}", fake);
    try equal(try u.fmt(a, "session={s}", .{u.after(name, ' ')}), http.header(m.headers, "Cookie"));
    try expect(!u.has(m.headers, "stolen") and !u.has(m.headers, "made up") and !u.has(m.headers, "Forwarded"));
}
test "Names go to who is new and all 1000 are distinct" {
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const g = &f.app.guests;
    const a = try g.who(gpa, .{ .address = "a" }, "", true);
    const b = try g.who(gpa, .{ .address = "b" }, "", true);
    const d = try g.who(gpa, .{ .address = "c" }, "", true);
    try expect(a != b and a != d and b != d);
    const old = a.token;
    a.open += 1;
    try expect(try g.who(gpa, .{ .address = "d" }, "", true) == b);
    try expect(try g.who(gpa, .{ .address = "a" }, &old, true) == a);
    b.open += 1;
    d.open += 1;
    _ = try g.who(gpa, .{ .address = "e" }, "", true);
    try equal(&old, &a.token);
    a.open -= 1;
    _ = try g.who(gpa, .{ .address = "f" }, "", true);
    _ = try g.who(gpa, .{ .address = "g" }, "", true);
    try expect(!u.eq(&old, &a.token));
    var seen: std.array_hash_map.String(void) = .empty;
    const alloc = f.arena.allocator();
    var moods = std.mem.tokenizeScalar(u8, guests.moods, ' ');
    while (moods.next()) |mood| {
        var birds = std.mem.tokenizeScalar(u8, guests.birds, ' ');
        while (birds.next()) |bird| try seen.put(alloc, try u.fmt(alloc, "{s} {s}", .{ mood, bird }), {});
    }
    try expect(seen.count() == 1000);
}
test "Join before the first change, and once again after reset" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    for (0..3) |_| _ = try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"Fine\"}", "");
    try expect(m.joined == 1);
    try f.app.back(f.arena.allocator());
    _ = try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"Fine\"}", "");
    try expect(m.joined == 2);
}

fn sockets() ![2]c_int {
    var pair: [2]c_int = undefined;
    if (c.socketpair(c.AF_UNIX, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0, &pair) != 0) return error.Socket;
    try http.timeout(pair[1], c.SO_RCVTIMEO, 3000);
    return pair;
}
fn subscribe(f: *Fixture, fd: c_int, after: Str, encoding: Str) !void {
    const a = f.arena.allocator();
    var v = proxy.Visit{ .a = a, .app = &f.app, .fd = fd };
    const r = try v.handle(.{ .verb = "GET", .path = "/api/v1/events", .query = try u.fmt(a, "after={s}", .{after}), .headers = try u.fmt(a, "Accept-Encoding: {s}\r\n", .{encoding}) }, 0);
    try expect(v.stream and r.status == 200);
}
fn change(a: A, seq: i64) !Str {
    return u.fmt(a, "event: change\nid: {d}\ndata: {{}}\n\n", .{seq});
}
fn hearing(f: *Fixture) !void {
    f.init();
    const a = f.arena.allocator();
    try f.app.live.event(&f.app, a, hi);
    for (11..13) |seq| try f.app.live.event(&f.app, a, try change(a, @intCast(seq)));
}
fn heard(a: A, fd: c_int, zip: bool) !Str {
    var input = http.Input{ .fd = fd };
    const headers = try input.head(a);
    try expect(u.starts(headers, "HTTP/1.1 200 "));
    try equal(if (zip) "gzip" else "", http.header(headers, "Content-Encoding"));
    var data: u.Buffer = .empty;
    while (true) {
        var len: u.Buffer = .empty;
        while (true) {
            const ch = try input.take();
            if (ch == '\r') break;
            try len.append(a, ch);
        }
        try expect(try input.take() == '\n');
        const n = try std.fmt.parseInt(usize, len.items, 16);
        for (0..n) |_| try data.append(a, try input.take());
        try expect(try input.take() == '\r' and try input.take() == '\n');
        if (input.at == input.end) {
            var p = c.struct_pollfd{ .fd = fd, .events = c.POLLIN };
            if (c.poll(&p, 1, 0) <= 0) break;
        }
    }
    return if (zip) unpack(a, data.items, false) else data.items;
}
test "Everyone hears the same changes and reset, with replay and compression" {
    var f = Fixture{};
    try hearing(&f);
    defer f.deinit();
    const a = f.arena.allocator();
    const small = try sockets();
    defer http.close(small[1]);
    const plain = try sockets();
    defer http.close(plain[1]);
    try subscribe(&f, small[0], "12", "gzip");
    try subscribe(&f, plain[0], "11", "identity");
    try f.app.live.event(&f.app, a, try change(a, 13));
    try f.app.back(a);
    const hello = "event: ping\ndata: {\"seq\":12,\"version\":\"1.2.3\"}\n\n";
    const reset = "event: reset\ndata: {\"seq\":10}\n\n";
    try equal(try std.mem.concat(a, u8, &.{ hello, try change(a, 13), reset }), try heard(a, small[1], true));
    try equal(try std.mem.concat(a, u8, &.{ hello, try change(a, 12), try change(a, 13), reset }), try heard(a, plain[1], false));
    const late = try sockets();
    defer http.close(late[1]);
    try subscribe(&f, late[0], "13", "identity");
    try equal(hi ++ reset, try heard(a, late[1], false));
}
test "Leaving frees a place. No followers after the monthly budget" {
    var f = Fixture{};
    try hearing(&f);
    defer f.deinit();
    const pair = try sockets();
    try subscribe(&f, pair[0], "12", "");
    try expect(f.app.live.followers.count() == 1);
    http.close(pair[1]);
    var p = c.struct_pollfd{ .fd = pair[0], .events = c.POLLIN };
    try expect(c.poll(&p, 1, 3000) > 0);
    f.app.live.leave(&f.app, pair[0]);
    try expect(f.app.live.followers.count() == 0 and f.app.people.online == 0);
    const other = try sockets();
    defer http.close(other[1]);
    try subscribe(&f, other[0], "12", "identity");
    _ = try heard(f.arena.allocator(), other[1], false);
    f.app.used.add(null, 2_000_000_000, filter.price(""));
    try f.app.live.tick(&f.app, f.arena.allocator());
    var buf: [1]u8 = undefined;
    try expect(c.recv(other[1], &buf, 1, 0) == 0);
}
test "A missed message larger than 64 KiB asks for a fresh board" {
    var f = Fixture{};
    try hearing(&f);
    defer f.deinit();
    const a = f.arena.allocator();
    const text = try u.fmt(a, "event: change\nid: 13\ndata: {{\"message\":\"{s}\"}}\n\n", .{try repeat(a, "a", 64 << 10)});
    try f.app.live.event(&f.app, a, text);
    const pair = try sockets();
    defer http.close(pair[1]);
    try subscribe(&f, pair[0], "12", "identity");
    try expect(u.has(try heard(a, pair[1], false), "event: reset\ndata: {\"seq\":13}\n\n"));
}
test "Someone joining arrives with their change, even across chunks" {
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const a = f.arena.allocator();
    const pair = try sockets();
    defer http.close(pair[0]);
    defer http.close(pair[1]);
    const text = hi ++ "event: change\nid: 11\ndata: {\"type\":\"board.shared\"}\n\nevent: change\nid: 12\ndata: {\"type\":\"card.created\"}\n\n";
    for ([_]Str{ text[0 .. hi.len - 1], text[hi.len - 1 ..] }) |part| try http.send(pair[0], try u.fmt(a, "{x}\r\n{s}\r\n", .{ part.len, part }));
    var in = http.Input{ .fd = pair[1], .chunked = true };
    for (0..2) |_| try f.app.live.event(&f.app, a, try in.event(a));
    try expect(f.app.live.last == 11 and f.app.live.recent.items.len == 0);
    try f.app.live.event(&f.app, a, try in.event(a));
    try expect(f.app.live.last == 12 and f.app.live.recent.items.len == 1);
    const plain = f.app.live.recent.items[0].plain;
    try expect(u.has(plain, "board.shared") and u.has(plain, "card.created"));
}
test "Answers are kept until a local write or a live change" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    const path = "/api/v1/boards/DEMO";
    _ = try f.get(path);
    _ = try f.get(path);
    try expect(m.calls == 1);
    _ = try f.ask("PATCH", "/api/v1/cards/1", "{\"title\":\"New\"}", "");
    const after = m.calls;
    _ = try f.get(path);
    try expect(m.calls == after + 1);
    const a = f.arena.allocator();
    try f.app.live.event(&f.app, a, try change(a, 1));
    _ = try f.get(path);
    try expect(m.calls == after + 2);
}
test "Reading never waits for a body or sends 100 Continue" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    for ([_]Str{
        "GET /b/DEMO HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\n",
        "HEAD /b/DEMO HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\n",
        "GET /api/v1/boards/DEMO HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab",
        "GET /api/v1/archive HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 100\r\n\r\n",
    }) |head| {
        const pair = try sockets();
        defer http.close(pair[1]);
        f.app.workers += 1;
        const thread = try std.Thread.spawn(.{}, proxy.serve, .{ &f.app, pair[0], 0 });
        defer thread.join();
        try http.send(pair[1], head);
        var buf: [1024]u8 = undefined;
        const n = c.recv(pair[1], &buf, buf.len, 0);
        try expect(n > 0);
        const line = u.before(buf[0..@intCast(n)], '\n');
        try expect(u.starts(line, "HTTP/1.1 ") and !u.has(line, " 100 "));
    }
}
test "A change that is over the limit is refused without its body, and only answers with a body say how long it is" {
    var m: Mock = undefined;
    try m.start();
    defer m.stop();
    var f = Fixture{};
    f.init();
    defer f.deinit();
    for (0..21) |i| {
        const pair = try sockets();
        defer http.close(pair[1]);
        f.app.workers += 1;
        const thread = try std.Thread.spawn(.{}, proxy.serve, .{ &f.app, pair[0], 0 });
        defer thread.join();
        try http.send(pair[1], "POST /api/v1/cards/x/comments HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\n");
        if (i < 20) try http.send(pair[1], "{}");
        var buf: [1024]u8 = undefined;
        const n = c.recv(pair[1], &buf, buf.len, 0);
        try expect(n > 0 and u.starts(&buf, if (i < 20) "HTTP/1.1 200" else "HTTP/1.1 429"));
        _ = c.shutdown(pair[1], c.SHUT_WR);
    }
    try expect(f.app.asking == 0);
    const a = f.arena.allocator();
    try expect(!u.has(try (http.Response{ .status = 304 }).wire(a, true, 0), "Content-Length"));
    try expect(u.has(try (http.Response{}).wire(a, true, 0), "Content-Length: 0\r\n"));
}
test "A reset waits for who talks to Boardie, and visitors wait for the reset" {
    var f = Fixture{};
    f.init();
    defer f.deinit();
    f.app.ready = false;
    const thread = try std.Thread.spawn(.{}, struct {
        fn go(app: *proxy.App) void {
            app.enter() catch unreachable;
        }
    }.go, .{&f.app});
    _ = c.usleep(30000);
    f.app.lock.lock();
    const inside = f.app.asking;
    f.app.ready = true;
    f.app.lock.unlock();
    thread.join();
    try expect(inside == 0 and f.app.asking == 1);
    f.app.exit();
}
