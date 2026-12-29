//! Asks the page behind a link what it is called. Whoever can change a card chooses the address, so the
//! server never goes where only it can get. The rules are those of the Go server, see PDR-027.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const apart = @import("apart.zig");
const Body = @import("body").Body;
const fetch = @import("fetch.zig");
const network = @import("address").network;
const page = @import("page.zig");
const url = @import("address").url;
const Url = url.Url;
const Address = network.Address;
const Range = network.Range;

/// Which pages the server asks: none, those on the internet, or also those on a private network.
pub const Which = enum { off, public, all };

const redirects = 5;
/// How many may wait for a page at a time, all together. Each keeps a thread.
const most = 32;

pub const Titles = struct {
    gpa: Allocator,
    io: Io,
    gate: Gate,
    waiting: std.atomic.Value(usize) = .init(0),
    /// For everything together.
    patience: Io.Duration = .fromSeconds(5),
    /// In a test, the port of a server on this computer that answers for every name on the internet.
    internet: if (builtin.is_test) u16 else void = if (builtin.is_test) 0 else {},

    pub fn init(gpa: Allocator, io: Io, which: Which, own: []const u8) Titles {
        return .{ .gpa = gpa, .io = io, .gate = .{ .which = which, .own = own } };
    }

    /// What a page says it is called, or nothing. It never says why, because that would tell what the
    /// server can reach.
    pub fn title(t: *Titles, a: Allocator, u: Url) error{ Busy, OutOfMemory }![]const u8 {
        if (!t.gate.page(u)) return "";
        defer _ = t.waiting.fetchSub(1, .acq_rel);
        if (t.waiting.fetchAdd(1, .acq_rel) >= most) return error.Busy;
        var job: Job = .{ .t = t, .a = a, .url = u };
        var future = t.io.concurrent(Job.run, .{&job}) catch return error.Busy;
        job.done.waitTimeout(t.io, .{ .duration = .{ .raw = t.patience, .clock = .awake } }) catch {};
        // Stops it when it is still busy.
        return future.cancel(t.io) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else "";
    }
};

pub const Job = struct {
    t: *Titles,
    a: Allocator,
    url: Url,
    done: Io.Event = .unset,

    fn run(j: *Job) anyerror![]const u8 {
        defer j.done.set(j.t.io);
        if (builtin.is_test) return j.look();
        return (try apart.ask(j.t.gpa, j.t.io, j.a, .{ .title = .{ .url = j.url, .which = j.t.gate.which, .own = j.t.gate.own } }, .{ .limit = 1 << 20 })).body;
    }

    fn look(j: *Job) anyerror![]const u8 {
        const io = j.t.io;
        var c = try fetch.client(j.t.gpa, io);
        defer c.deinit();
        c.read_buffer_size = 64 << 10;
        var u = j.url;
        for (0..redirects + 1) |_| switch (try j.ask(&c, u)) {
            .title => |s| return short(u.at()[0], s),
            .elsewhere => |to| {
                // Every address on the way is checked, not only the first.
                u = try u.resolve(j.a, to);
                if (!j.t.gate.page(u)) return "";
            },
        };
        return "";
    }

    const Answer = union(enum) { title: []const u8, elsewhere: []const u8 };

    fn ask(j: *Job, c: *std.http.Client, u: Url) !Answer {
        const a = j.a;
        const given, const given_port = u.at();
        // One of IPv6 can have a zone, which is only for networks that nobody gets to.
        const host = if (url.six(given)) |x| try std.fmt.allocPrint(a, "{f}", .{x}) else std.mem.cutSuffix(u8, given, ".") orelse given;
        if (host.len == 0 or host.len > 253) return error.BadAddress;
        for (host) |x| if (!std.ascii.isAlphanumeric(x) and std.mem.findScalar(u8, "-_.:", x) == null) return error.BadAddress;
        const port = if (given_port.len > 0) try std.fmt.parseInt(u16, given_port, 10) else null;
        const tls = eql(u8, u.scheme, "https");
        const connection = if (builtin.is_test and j.t.internet > 0) try j.pretend(c, host, port, tls) else try fetch.connect(c, a, .{ .bytes = host }, port, tls, &j.t.gate, Gate.open);
        const path = try u.escapedPath(a);
        var request = c.request(.GET, .{
            .scheme = u.scheme,
            .host = .{ .percent_encoded = host },
            .port = port,
            .path = .{ .percent_encoded = if (path.len > 0) path else "/" },
            .query = if (u.force_query or u.query.len > 0) .{ .percent_encoded = u.query } else null,
        }, .{
            .connection = connection,
            // They are followed here, because each is checked.
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{
                .host = .{ .override = std.mem.cutSuffix(u8, u.host, ":") orelse u.host },
                .user_agent = .{ .override = "Mozilla/5.0 (compatible; boardie)" },
                .accept_encoding = .{ .override = "gzip" },
            },
            .extra_headers = &.{.{ .name = "accept", .value = "text/html, application/xhtml+xml" }},
        }) catch |e| {
            c.connection_pool.release(connection, j.t.io);
            return e;
        };
        defer request.deinit();
        try request.sendBodiless();
        var response = try request.receiveHead(&.{});
        return read(a, &response);
    }

    /// Reads an answer from its head on, as far as the title.
    pub fn read(a: Allocator, response: *std.http.Client.Response) !Answer {
        const status = @backingInt(response.head.status);
        switch (status) {
            301, 302, 303, 307, 308 => if (response.head.location) |l| if (l.len > 0) return .{ .elsewhere = try a.dupe(u8, l) },
            else => {},
        }
        const kind = try a.dupe(u8, response.head.content_type orelse "");
        const about = try page.mediaType(a, kind) orelse return .{ .title = "" };
        if (status >= 400 or !eql(u8, about.type, "text/html") and !eql(u8, about.type, "application/xhtml+xml")) return .{ .title = "" };
        var body: Body = .of(response, try a.alloc(u8, 4096), std.math.maxInt(u64));
        switch (response.head.content_encoding) {
            .identity => return .{ .title = try page.title(a, &body.reader, kind) },
            .gzip => {
                var plain_text: std.compress.flate.Decompress = .init(&body.reader, .gzip, try a.alloc(u8, std.compress.flate.max_window_len));
                return .{ .title = try page.title(a, &plain_text.reader, kind) };
            },
            // Nothing else was asked for.
            else => return .{ .title = "" },
        }
    }

    fn pretend(j: *Job, c: *std.http.Client, host: []const u8, port: ?u16, tls: bool) !*std.http.Client.Connection {
        const at = Address.parse(if (std.mem.startsWith(u8, host, "inside.")) "10.0.0.5" else if (std.mem.startsWith(u8, host, "own.")) "127.0.0.1" else host) orelse Address.parse("93.184.215.14").?;
        if (!j.t.gate.open(at)) return error.InsideANetwork;
        const name: Io.net.HostName = .{ .bytes = host };
        return c.connectTcpOptions(.{ .host = .{ .bytes = "127.0.0.1" }, .port = j.t.internet, .protocol = if (tls) .tls else .plain, .proxied_host = name, .proxied_port = port });
    }
};

/// Asks in this process, however long it takes.
pub fn direct(gpa: Allocator, io: Io, a: Allocator, which: Which, own: []const u8, u: Url) anyerror!fetch.Answer {
    var t: Titles = .init(gpa, io, which, own);
    var job: Job = .{ .t = &t, .a = a, .url = u };
    return .{ .status = 200, .body = try job.look() };
}

/// All that GitHub puts around the title of a pull request or issue goes: "Title by sam · Pull Request #1 ·
/// a/b · GitHub".
fn short(host: []const u8, title: []const u8) []const u8 {
    if (!eql(u8, host, "github.com")) return title;
    const dot = " · ";
    var rest = std.mem.cutSuffix(u8, title, dot ++ "GitHub") orelse title;
    const repository = std.mem.findLast(u8, rest, dot) orelse return title;
    const name = rest[repository + dot.len ..];
    const slash = std.mem.findScalar(u8, name, '/') orelse return title;
    if (slash == 0 or slash + 1 == name.len) return title;
    for (name, 0..) |c, i| if (i != slash and !std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') return title;
    rest = rest[0..repository];
    const number = std.mem.findLast(u8, rest, dot) orelse return title;
    const which = rest[number + dot.len ..];
    const digits = std.mem.cutPrefix(u8, which, "Pull Request #") orelse std.mem.cutPrefix(u8, which, "Issue #") orelse return title;
    if (digits.len == 0) return title;
    for (digits) |c| if (!std.ascii.isDigit(c)) return title;
    rest = rest[0..number];
    if (rest.len == 0) return title;
    const by = std.mem.findLast(u8, rest, " by ") orelse return rest;
    const who = rest[by + " by ".len ..];
    return if (by > 0 and who.len > 0 and std.mem.findScalar(u8, who, ' ') == null) rest[0..by] else rest;
}

/// Says where a request may go.
pub const Gate = struct {
    which: Which,
    /// The host name of this server.
    own: []const u8,
    /// The addresses of this server, each with the size of its network. Only tests give them.
    ours: ?[]const Range = null,

    /// Checks an address before it is looked up.
    fn page(g: *const Gate, u: Url) bool {
        if (g.which == .off or !eql(u8, u.scheme, "http") and !eql(u8, u.scheme, "https") or u.user) return false;
        const host, const port = u.at();
        // The Go server knows how a name in another script is looked up, such as xn--gre-8ka.example. This
        // one doesn't, so it can't tell whether it is its own name.
        if (!plain(host)) return false;
        // A request from the server itself can count as one from the local network, and see more than others do.
        if (std.ascii.eqlIgnoreCase(bare(host), bare(g.own))) return false;
        if (!plain(g.own) and std.ascii.findIgnoreCase(host, "xn--") != null) return false;
        return g.which == .all or port.len == 0 or eql(u8, port, "80") or eql(u8, port, "443");
    }

    /// Checks the address that a name turned out to have, right before connecting to it. So a name that has
    /// another one a moment later doesn't get past.
    fn open(g: *const Gate, a: Address) bool {
        if (in(&platform, a)) return false;
        const around = Around.of(g) orelse return false;
        defer around.end();
        if (around.has(a, g.which != .all)) return false;
        if (in(&near, a)) return g.which == .all;
        return !in(&closed, a) and (a.four() != null or given_out.has(a));
    }
};

fn plain(host: []const u8) bool {
    for (host) |c| if (c >= 0x80) return false;
    return true;
}

fn bare(host: []const u8) []const u8 {
    return std.mem.cutSuffix(u8, host, ".") orelse host;
}

/// Networks that a setting opens: at home, in an office, or over a VPN such as Tailscale.
const near = ranges(&.{ "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "fc00::/7" });

/// Addresses that look public and aren't: they are for one network, for tests, or have another address in them.
const closed = ranges(&.{
    "0.0.0.0/8",      "10.0.0.0/8",     "100.64.0.0/10", "127.0.0.0/8",     "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.0.2.0/24",
    "192.88.99.0/24", "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "224.0.0.0/3",   "2001::/23",    "2001:db8::/32",
    "2002::/16",      "3fff::/20",
});

/// Every address of IPv6 that is given out. The rest is for something else.
const given_out = ranges(&.{"2000::/3"})[0];

/// Addresses that clouds answer on with the secrets of a server, inside the networks that a setting opens or
/// on one that looks public.
const platform = ranges(&.{ "100.100.100.200/32", "168.63.129.16/32", "fd00:ec2::/32", "fd20:ce::/32" });

fn ranges(comptime all: []const []const u8) [all.len]Range {
    @setEvalBranchQuota(100_000);
    comptime {
        var out: [all.len]Range = undefined;
        for (all, &out) |s, *o| o.* = Range.parse(s).?;
        const done = out;
        return done;
    }
}

fn in(all: []const Range, a: Address) bool {
    for (all) |r| if (r.has(a)) return true;
    return false;
}

const Interface = extern struct {
    next: ?*Interface,
    name: [*:0]const u8,
    flags: c_uint,
    address: ?*const std.c.sockaddr,
    mask: ?*const std.c.sockaddr,
    other: ?*const std.c.sockaddr,
    data: ?*anyopaque,
};
extern "c" fn getifaddrs(out: *?*Interface) c_int;
extern "c" fn freeifaddrs(all: ?*Interface) void;

/// The addresses of this server, as they are now.
const Around = union(enum) {
    given: []const Range,
    all: ?*Interface,

    /// Nothing when they can't be read. Then nothing is open.
    fn of(g: *const Gate) ?Around {
        if (g.ours) |x| return .{ .given = x };
        var all: ?*Interface = null;
        return if (getifaddrs(&all) == 0) .{ .all = all } else null;
    }

    fn end(x: Around) void {
        if (x == .all) freeifaddrs(x.all);
    }

    fn has(x: Around, a: Address, network_too: bool) bool {
        switch (x) {
            // With IPv6, everything at home has an address that looks public.
            .given => |all| for (all) |r| if (r.a.eql(a) or network_too and r.has(a)) return true,
            .all => |first| {
                var next = first;
                while (next) |i| : (next = i.next) {
                    const own = addressOf(i.address) orelse continue;
                    if (own.eql(a)) return true;
                    const mask = addressOf(i.mask) orelse continue;
                    // The mask of IPv4 is written as an address too, which starts with 80 zeros.
                    const bits = @as(u8, @popCount(std.mem.readInt(u128, &mask.b, .big))) + @as(u8, if (own.four() != null) 80 else 0);
                    if (network_too and (Range{ .a = own, .bits = bits }).has(a)) return true;
                }
            },
        }
        return false;
    }

    fn addressOf(s: ?*const std.c.sockaddr) ?Address {
        const x = s orelse return null;
        return switch (x.family) {
            std.c.AF.INET => .v4(@bitCast(@as(*align(1) const std.c.sockaddr.in, @ptrCast(x)).addr)),
            std.c.AF.INET6 => .{ .b = @as(*align(1) const std.c.sockaddr.in6, @ptrCast(x)).addr },
            else => null,
        };
    }
};

// Tests

const testing = std.testing;

test "addresses that a name may have" {
    const mine = [_]Range{ Range.parse("8.8.4.4/24").?, Range.parse("2a02:1234:5:6::10/64").? };
    for ([_]struct { []const u8, bool, bool }{
        .{ "93.184.215.14", true, true },      .{ "2606:4700::1111", true, true },   .{ "::ffff:93.184.215.14", true, true },
        .{ "10.0.0.1", false, true },          .{ "172.20.0.2", false, true },       .{ "192.168.1.1", false, true },
        .{ "100.101.1.2", false, true },       .{ "fd12::1", false, true },          .{ "::ffff:192.168.1.1", false, true },
        .{ "127.0.0.1", false, false },        .{ "127.1.2.3", false, false },       .{ "::1", false, false },
        .{ "::ffff:127.0.0.1", false, false }, .{ "0.0.0.0", false, false },         .{ "::", false, false },
        .{ "169.254.169.254", false, false },  .{ "100.100.100.200", false, false }, .{ "fd00:ec2::254", false, false },
        .{ "fe80::1", false, false },          .{ "fe80::1%eth0", false, false },    .{ "224.0.0.1", false, false },
        .{ "255.255.255.255", false, false },  .{ "ff02::1", false, false },         .{ "198.18.0.1", false, false },
        .{ "192.0.2.1", false, false },        .{ "64:ff9b::a00:1", false, false },  .{ "2002:a00:1::", false, false },
        .{ "2001::1", false, false },          .{ "::a00:1", false, false },         .{ "fec0::1", false, false },
        .{ "8.8.4.4", false, false },          .{ "::ffff:8.8.4.4", false, false },  .{ "2a02:1234:5:6::10", false, false },
        .{ "168.63.129.16", false, false },
        // Next to this server, and further away.
           .{ "2a02:1234:5:6::1", false, true }, .{ "8.8.4.1", false, true },
        .{ "2a02:1234:5:7::1", true, true },   .{ "8.8.8.8", true, true },
    }) |x| {
        errdefer std.debug.print("{s}\n", .{x[0]});
        const a = Address.parse(x[0]).?;
        try testing.expectEqual(x[1], (Gate{ .which = .public, .own = "", .ours = &mine }).open(a));
        try testing.expectEqual(x[2], (Gate{ .which = .all, .own = "", .ours = &mine }).open(a));
    }
    // The real ones of this computer.
    const around = Around.of(&.{ .which = .all, .own = "" }).?;
    defer around.end();
    try testing.expect(around.has(.v4(.{ 127, 0, 0, 1 }), false) and !around.has(.v4(.{ 127, 9, 9, 9 }), false));
    try testing.expect(around.has(.v4(.{ 127, 9, 9, 9 }), true) and !around.has(.v4(.{ 93, 184, 215, 14 }), true));
}

test "pages that may be asked" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const g: Gate = .{ .which = .public, .own = "boardie.example.org" };
    for ([_]struct { []const u8, bool }{
        .{ "https://example.com/a?b", true },             .{ "http://example.com:80", true },
        .{ "https://example.com:443/", true },            .{ "https://example.com:8443/", false },
        .{ "http://example.com:22/", false },             .{ "ftp://example.com/", false },
        .{ "https://a:b@example.com/", false },           .{ "https://boardie.example.org/b/HOME", false },
        .{ "https://BOARDIE.example.org./", false },
        .{ "https://boardie。example。org/", false },
        .{ "https://ｂｏａｒｄｉｅ.example.org。/", false },
        .{ "https://boar%C2%ADdie.example.org/", false }, .{ "https://a_b.example.org/", true },
        .{ "https://xn--gre-6ka8i.example.org/", true },
    }) |x| {
        errdefer std.debug.print("{s}\n", .{x[0]});
        try testing.expectEqual(x[1], g.page(try .parse(arena.allocator(), x[0])));
    }
    const u: Url = try .parse(arena.allocator(), "http://nas:5000/");
    try testing.expect((Gate{ .which = .all, .own = "" }).page(u) and !(Gate{ .which = .off, .own = "" }).page(u));
    try testing.expect(!(Gate{ .which = .public, .own = "grüße.example.org" }).page(try .parse(arena.allocator(), "https://xn--gre-6ka8i.example.org/")));
}

test short {
    for ([_][2][]const u8{
        .{ "Swipes pass by lists by sam · Pull Request #1 · a/b · GitHub", "Swipes pass by lists" },
        .{ "Swipes pass by the lists · Issue #12 · a.b/c_d-e", "Swipes pass by the lists" },
        .{ "One · Two · Issue #1 · a/b", "One · Two" },
        .{ "By sam · Pull Request #1 · a/b/c · GitHub", "By sam · Pull Request #1 · a/b/c · GitHub" },
        .{ "One · Pull Request #x · a/b", "One · Pull Request #x · a/b" },
        .{ "a/b: about it", "a/b: about it" },
    }) |x| try testing.expectEqualStrings(x[1], short("github.com", x[0]));
    try testing.expectEqualStrings("One · Issue #1 · a/b", short("example.com", "One · Issue #1 · a/b"));
}

/// A server on this computer for a test, which answers one request after the other.
const Pages = struct {
    server: Io.net.Server,
    seen: std.ArrayList(u8) = .empty,
    receiving: Io.Event = .unset,
    responding: Io.Event = .unset,
    future: Io.Future(void) = undefined,

    fn start(p: *Pages, answer: *const fn (*Pages, []const u8, *Io.Writer) anyerror!void) !void {
        p.* = .{ .server = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(testing.io, .{}) };
        p.future = try testing.io.concurrent(run, .{ p, answer });
    }

    fn stop(p: *Pages) void {
        p.future.cancel(testing.io);
        p.server.deinit(testing.io);
        p.seen.deinit(testing.allocator);
    }

    fn run(p: *Pages, answer: *const fn (*Pages, []const u8, *Io.Writer) anyerror!void) void {
        while (true) {
            const stream = p.server.accept(testing.io) catch return;
            defer stream.close(testing.io);
            var rb: [8192]u8, var wb: [4096]u8 = .{ undefined, undefined };
            var input = stream.reader(testing.io, &rb);
            var out = stream.writer(testing.io, &wb);
            p.receiving.set(testing.io);
            const head = while (true) {
                if (std.mem.find(u8, input.interface.buffered(), "\r\n\r\n")) |i| break input.interface.buffered()[0..i];
                input.interface.fillMore() catch {
                    // Readers wrap cancellation in ReadFailed. It is delivered only once.
                    if (input.err) |e| if (e == error.Canceled) return;
                    break "";
                };
            };
            if (head.len == 0) continue;
            p.seen.appendSlice(testing.allocator, head) catch {};
            answer(p, head, &out.interface) catch |e| {
                // Writers wrap it in WriteFailed; sleep can return Canceled directly.
                if (e == error.Canceled) return;
                if (out.err) |cause| if (cause == error.Canceled) return;
            };
            out.interface.flush() catch {
                if (out.err) |e| if (e == error.Canceled) return;
            };
        }
    }
};

test "stopping a page server while it reads" {
    var pages: Pages = undefined;
    try pages.start(struct {
        fn answer(_: *Pages, _: []const u8, _: *Io.Writer) !void {
            return error.UnexpectedRequest;
        }
    }.answer);
    defer pages.stop();
    const stream = try pages.server.socket.address.connect(testing.io, .{ .mode = .stream });
    defer stream.close(testing.io);
    try pages.receiving.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromSeconds(2), .clock = .awake } });
    // Keep the connection open without a head while canceling the reader.
    pages.future.cancel(testing.io);
    try testing.expectEqual(0, pages.seen.items.len);
}

test "stopping a page server while it writes" {
    var pages: Pages = undefined;
    try pages.start(struct {
        fn answer(p: *Pages, _: []const u8, w: *Io.Writer) !void {
            p.responding.set(testing.io);
            // The client does not read. Cancellation must also pass through WriteFailed.
            while (true) try w.splatByteAll('x', 4096);
        }
    }.answer);
    defer pages.stop();
    const stream = try pages.server.socket.address.connect(testing.io, .{ .mode = .stream });
    defer stream.close(testing.io);
    var buffer: [128]u8 = undefined;
    var out = stream.writer(testing.io, &buffer);
    try out.interface.writeAll("GET / HTTP/1.1\r\nHost: example.com\r\n\r\n");
    try out.interface.flush();
    try pages.responding.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromSeconds(2), .clock = .awake } });
    pages.future.cancel(testing.io);
    try testing.expect(std.mem.startsWith(u8, pages.seen.items, "GET / HTTP/1.1"));
}

test "titles of pages" {
    const f = struct {
        fn html(w: *Io.Writer, title: []const u8) !void {
            try w.print("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<!doctype html><html><head><script>'<title>no</title>'</script><title>{s}</title></head><body><svg><title>Icon</title></svg>", .{title});
        }

        fn answer(_: *Pages, head: []const u8, w: *Io.Writer) !void {
            const at = head[4..std.mem.findScalarPos(u8, head, 4, ' ').?];
            const mark = std.mem.findScalar(u8, at, '?') orelse at.len;
            const path = at[0..mark];
            const is = struct {
                fn f(x: []const u8, y: []const u8) bool {
                    return eql(u8, x, y);
                }
            }.f;
            if (is(path, "/to")) return w.print("HTTP/1.1 302 Found\r\nSet-Cookie: a=b\r\nLocation: {s}\r\nContent-Length: 0\r\n\r\n", .{at[mark + 1 ..]});
            if (is(path, "/loop")) return w.writeAll("HTTP/1.1 302 Found\r\nLocation: /loop\r\nContent-Length: 0\r\n\r\n");
            if (is(path, "/end")) return html(w, "The end");
            if (is(path, "/missing")) return w.writeAll("HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\n\r\n<title>Not found</title>");
            if (is(path, "/broken")) return w.writeAll("HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/html\r\n\r\n<title>Broken</title>");
            if (is(path, "/text")) return w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n<title>Text</title>");
            if (is(path, "/latin")) return w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=iso-8859-1\r\n\r\n<title>Gr\xfc\xdfe</title>");
            if (is(path, "/untitled")) return w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<body><svg><title>Icon</title></svg>");
            if (is(path, "/empty")) return html(w, "");
            if (is(path, "/chunks")) return w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n9\r\n<title>Ch\r\n10\r\nunks</title><p>x\r\n0\r\n\r\n");
            if (is(path, "/heads")) {
                try w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nX-Long: ");
                try w.splatByteAll('x', 40 << 10);
                return w.writeAll("\r\n\r\n<title>Long head</title>");
            }
            if (is(path, "/late") or is(path, "/long")) {
                try w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<head><script>");
                try w.splatByteAll('x', if (is(path, "/late")) 700 << 10 else 2 << 20);
                return w.writeAll("</script><title>Late</title>");
            }
            if (is(path, "/zip")) {
                try w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\n\r\n");
                var room: [std.compress.flate.max_window_len * 2]u8 = undefined;
                var zip: std.compress.flate.Compress = try .init(w, &room, .gzip, .default);
                try zip.writer.writeAll("<title>Zipped</title>");
                return zip.finish();
            }
            if (is(path, "/a/b/pull/1")) return html(w, "Swipes pass by lists by sam · Pull Request #1 · a/b · GitHub");
            return html(w, "  Say &amp; do\n  &lt;b&gt; ");
        }
    };
    var pages: Pages = undefined;
    try pages.start(f.answer);
    defer pages.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Titles = .init(testing.allocator, testing.io, .public, "boardie.example.org");
    t.gate.ours = &.{};
    t.internet = pages.server.socket.address.getPort();
    for ([_][2][]const u8{
        // The test has no certificate.
        .{ "https://example.org", "" },
        .{ "http://example.com/", "Say & do <b>" },
        .{ "http://example.com", "Say & do <b>" },
        .{ "http://[2606:4700::1111]/", "Say & do <b>" },
        .{ "http://a_b.example.com./é?a b", "Say & do <b>" },
        .{ "http://example.com/missing", "" },
        .{ "http://example.com/broken", "" },
        .{ "http://example.com/text", "" },
        .{ "http://example.com/latin", "Grüße" },
        .{ "http://example.com/untitled", "" },
        .{ "http://example.com/empty", "" },
        .{ "http://example.com/chunks", "Chunks" },
        .{ "http://example.com/zip", "Zipped" },
        .{ "http://example.com/heads", "Long head" },
        .{ "http://example.com/late", "Late" },
        .{ "http://example.com/long", "" },
        .{ "http://github.com/a/b/pull/1", "Swipes pass by lists" },
        .{ "http://example.com/a/b/pull/1", "Swipes pass by lists by sam · Pull Request #1 · a/b · GitHub" },
        .{ "http://example.com/to?http://example.org/end", "The end" },
        .{ "http://example.com/to?/to?/to?/end", "The end" },
        .{ "http://example.com/to?/to?/to?/to?/to?/end", "The end" },
        .{ "http://example.com/to?/to?/to?/to?/to?/to?/end", "" },
        .{ "http://example.com/loop", "" },
        .{ "http://example.com/to?http://inside.example.com/", "" },
        .{ "http://example.com/to?http://169.254.169.254/", "" },
        .{ "http://example.com/to?http://boardie.example.org/", "" },
        .{ "http://example.com/to?http://example.com:8080/", "" },
        .{ "http://example.com/to?http://a:b@example.com/", "" },
        .{ "http://example.com/to?file:///etc/passwd", "" },
        .{ "http://inside.example.com/", "" },
        .{ "http://own.example.com/", "" },
        .{ "http://boardie.example.org/", "" },
        .{ "codex://threads/1", "" },
    }) |x| {
        errdefer std.debug.print("{s}\n", .{x[0]});
        try testing.expectEqualStrings(x[1], try t.title(a, try .parse(a, x[0])));
    }
    // Nothing of what it was told goes on to the next, and nobody inside a network was asked.
    for ([_][]const u8{ "referer", "cookie", "host: inside", "host: own", "host: 169", "host: boardie", "zig" }) |s| {
        errdefer std.debug.print("{s}\n", .{s});
        try testing.expect(std.ascii.findIgnoreCase(pages.seen.items, s) == null);
    }
    try testing.expect(std.mem.find(u8, pages.seen.items, "GET /%C3%A9?a b HTTP/1.1\r\nhost: a_b.example.com.\r\n") != null);
    try testing.expectEqual(0, t.waiting.load(.monotonic));
}

test "a page that never ends" {
    var pages: Pages = undefined;
    try pages.start(struct {
        fn f(_: *Pages, _: []const u8, w: *Io.Writer) !void {
            try w.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n");
            while (true) {
                try w.writeAll("<meta>");
                try w.flush();
                try testing.io.sleep(.fromMilliseconds(20), .awake);
            }
        }
    }.f);
    defer pages.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var t: Titles = .init(testing.allocator, testing.io, .public, "");
    t.gate.ours = &.{};
    t.internet = pages.server.socket.address.getPort();
    t.patience = .fromMilliseconds(200);
    const start = Io.Clock.awake.now(testing.io);
    try testing.expectEqualStrings("", try t.title(arena.allocator(), try .parse(arena.allocator(), "http://example.com/")));
    try testing.expect(start.durationTo(Io.Clock.awake.now(testing.io)).toMilliseconds() < 2000);
}

test "this computer is never asked" {
    var pages: Pages = undefined;
    try pages.start(struct {
        fn f(_: *Pages, _: []const u8, _: *Io.Writer) !void {}
    }.f);
    defer pages.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Which{ .off, .public, .all }) |which| for ([_][]const u8{ "127.0.0.1", "localhost", "[::1]", "0.0.0.0", "2130706433", "[::ffff:127.0.0.1]" }) |host| {
        var t: Titles = .init(testing.allocator, testing.io, which, "example.com");
        const at = try std.fmt.allocPrint(a, "http://{s}:{d}/", .{ host, pages.server.socket.address.getPort() });
        try testing.expectEqualStrings("", try t.title(a, try .parse(a, at)));
    };
    try testing.expectEqual(0, pages.seen.items.len);
}
