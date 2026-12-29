//! Requests to other servers: the sign-in provider, and programs that are known by a web address.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const net = Io.net;
const apart = @import("apart.zig");
const Body = @import("body").Body;
const network = @import("address").network;
const Address = network.Address;

pub const Ask = struct {
    url: []const u8,
    /// A form to send. Without one, it is only read.
    form: ?[]const u8 = null,
    authorization: ?[]const u8 = null,
    /// Whether the address comes from a stranger. Then it can't be one inside a network, and
    /// nothing is followed from there.
    stranger: bool = false,
    accept: []const u8 = "application/json",
    /// The site whose pages want to use the answer.
    origin: []const u8 = "",
    /// Whether to go on where the answer says that it is somewhere else.
    follow: bool = true,
    limit: usize = 1 << 20,
    seconds: i64 = 10,
};

pub const Answer = struct {
    status: u16,
    body: []const u8,
    /// The sites whose pages can use it.
    allows: []const u8 = "",
    kind: []const u8 = "",
    /// How long it may be kept.
    cache: []const u8 = "",
    /// Where it is, when that is somewhere else.
    location: []const u8 = "",
};

/// Something that asks other servers, for one request. It trusts what this machine trusts now. The library
/// reads the certificates only once, and only when it makes the connection itself. After that it would
/// judge all others by the time of that moment, and refuse what was made later.
pub fn client(gpa: std.mem.Allocator, io: Io) !std.http.Client {
    var c: std.http.Client = .{ .allocator = gpa, .io = io };
    errdefer c.ca_bundle.deinit(gpa);
    const now = Io.Clock.real.now(io);
    try c.ca_bundle.rescan(gpa, io, now);
    c.now = now;
    return c;
}

/// Connects to a server, unless its address isn't open. The name is only looked up once, so it can't lead
/// somewhere else after the check.
pub fn connect(c: *std.http.Client, a: std.mem.Allocator, host: net.HostName, chosen: ?u16, tls: bool, context: anytype, comptime open: fn (@TypeOf(context), Address) bool) !*std.http.Client.Connection {
    const port = chosen orelse @as(u16, if (tls) 443 else 80);
    var room: [16]net.HostName.LookupResult = undefined;
    var found: Io.Queue(net.HostName.LookupResult) = .init(&room);
    try host.lookup(c.io, &found, .{ .port = port });
    var problem: anyerror = error.NoAddress;
    while (found.getOneUncancelable(c.io)) |x| switch (x) {
        .address => |ip| {
            const address: Address = .from(ip);
            if (!open(context, address)) {
                problem = error.InsideANetwork;
                continue;
            }
            const at = try std.fmt.allocPrint(a, "{f}", .{address});
            // Many have an address of IPv6 too, and not every server can reach those.
            return c.connectTcpOptions(.{ .host = .{ .bytes = at }, .port = port, .protocol = if (tls) .tls else .plain, .proxied_host = host, .proxied_port = port }) catch |e| {
                if (e == error.Canceled) return e;
                problem = e;
                continue;
            };
        },
        .canonical_name => {},
    } else |_| {}
    return problem;
}

/// How many requests may wait for another server at a time. Each keeps a thread, and that server can take
/// as long as it likes.
const most = 32;
/// How many of them for addresses that strangers chose, as with the Go server's library, and how many of
/// those for one site.
const most_strangers = 16;
const most_each = 4;

pub const Fetch = struct {
    gpa: std.mem.Allocator,
    io: Io,
    /// Without another process, for a server that is trusted. The program with the tests has no such command.
    here: bool = builtin.is_test,
    lock: Io.Mutex = .init,
    waiting: u32 = 0,
    /// The sites that strangers wait for. Nobody waits where it is 0.
    sites: [most_strangers]u64 = @splat(0),

    pub fn init(gpa: std.mem.Allocator, io: Io) Fetch {
        return .{ .gpa = gpa, .io = io };
    }

    /// Takes a place among those who wait. What strangers choose never takes the place of anything else.
    fn enter(f: *Fetch, site: u64) error{Busy}!usize {
        f.lock.lockUncancelable(f.io);
        defer f.lock.unlock(f.io);
        if (site == 0) {
            if (f.waiting == most) return error.Busy;
            f.waiting += 1;
            return 0;
        }
        var same: usize = 0;
        for (f.sites) |x| same += @intFromBool(x == site);
        if (same >= most_each) return error.Busy;
        const place = std.mem.findScalar(u64, &f.sites, 0) orelse return error.Busy;
        f.sites[place] = site;
        return place;
    }

    fn leave(f: *Fetch, site: u64, place: usize) void {
        f.lock.lockUncancelable(f.io);
        defer f.lock.unlock(f.io);
        if (site == 0) f.waiting -= 1 else f.sites[place] = 0;
    }

    const Job = struct {
        gpa: std.mem.Allocator,
        io: Io,
        a: std.mem.Allocator,
        ask: Ask,
        here: bool,
        done: Io.Event = .unset,

        fn run(j: *Job) anyerror!Answer {
            defer j.done.set(j.io);
            if (j.here) return direct(j.gpa, j.io, j.a, j.ask);
            return apart.ask(j.gpa, j.io, j.a, .{ .page = j.ask }, .{ .limit = j.ask.limit });
        }
    };

    /// Asks, and waits a limited time for the whole answer.
    pub fn get(f: *Fetch, a: std.mem.Allocator, ask: Ask) !Answer {
        const site = if (ask.stranger) std.hash.Wyhash.hash(0, network.site(try std.ascii.allocLowerString(a, ask.url))) | 1 else 0;
        const place = try f.enter(site);
        defer f.leave(site, place);
        var job: Job = .{ .gpa = f.gpa, .io = f.io, .a = a, .ask = ask, .here = f.here };
        var future = try f.io.concurrent(Job.run, .{&job});
        job.done.waitTimeout(f.io, .{ .duration = .{ .raw = .fromSeconds(ask.seconds), .clock = .awake } }) catch {};
        // Stops it when it is still busy.
        return future.cancel(f.io);
    }
};

/// Asks in this process, however long it takes.
pub fn direct(gpa: std.mem.Allocator, io: Io, a: std.mem.Allocator, asked: Ask) anyerror!Answer {
    const uri: std.Uri = try .parse(asked.url);
    var c = try client(gpa, io);
    defer c.deinit();
    const given = if (asked.stranger) try public(&c, a, uri) else null;
    const method: std.http.Method = if (asked.form != null) .POST else .GET;
    const headers = [_]std.http.Header{ .{ .name = "accept", .value = asked.accept }, .{ .name = "origin", .value = asked.origin } };
    var request = c.request(method, uri, .{
        .connection = given,
        .redirect_behavior = if (asked.stranger or asked.form != null) .not_allowed else if (asked.follow) @fromBackingInt(3) else .unhandled,
        .keep_alive = false,
        .headers = .{
            .accept_encoding = .omit,
            .user_agent = .{ .override = "boardie" },
            .authorization = if (asked.authorization) |x| .{ .override = x } else .omit,
            .content_type = if (asked.form != null) .{ .override = "application/x-www-form-urlencoded" } else .omit,
        },
        .extra_headers = headers[0..if (asked.origin.len > 0) 2 else 1],
    }) catch |e| {
        if (given) |x| c.connection_pool.release(x, io);
        return e;
    };
    defer request.deinit();
    if (asked.form) |form| try request.sendBodyComplete(try a.dupe(u8, form)) else try request.sendBodiless();
    var redirects: [4096]u8 = undefined;
    var response = try request.receiveHead(&redirects);
    return read(a, &response, asked.limit);
}

/// Reads an answer from its head on, and nothing past the limit.
pub fn read(a: std.mem.Allocator, response: *std.http.Client.Response, limit: usize) !Answer {
    var out: Io.Writer = .fixed(try a.alloc(u8, limit));
    // What the head holds is gone once the rest is read.
    var answer: Answer = .{ .status = @backingInt(response.head.status), .body = "" };
    if (response.head.location) |l| answer.location = try a.dupe(u8, l);
    var lines = std.mem.splitSequence(u8, response.head.bytes, "\r\n");
    while (lines.next()) |line| {
        const colon = std.mem.findScalar(u8, line, ':') orelse continue;
        inline for (.{ .{ "access-control-allow-origin", "allows" }, .{ "content-type", "kind" }, .{ "cache-control", "cache" } }) |x| {
            if (std.ascii.eqlIgnoreCase(line[0..colon], x[0])) @field(answer, x[1]) = try a.dupe(u8, std.mem.trim(u8, line[colon + 1 ..], " \t"));
        }
    }
    var transfer: [1024]u8 = undefined;
    var body: Body = .of(response, &transfer, std.math.maxInt(u64));
    _ = body.reader.streamRemaining(&out) catch |e| return if (e == error.WriteFailed) error.TooLarge else e;
    answer.body = out.buffered();
    return answer;
}

fn public(c: *std.http.Client, a: std.mem.Allocator, uri: std.Uri) !*std.http.Client.Connection {
    var b: [net.HostName.max_len]u8 = undefined;
    const host: net.HostName = .{ .bytes = try a.dupe(u8, (try net.HostName.fromUri(uri, &b)).bytes) };
    return connect(c, a, host, uri.port, std.mem.eql(u8, uri.scheme, "https"), {}, struct {
        fn open(_: void, x: Address) bool {
            return !x.special();
        }
    }.open);
}

test "how many wait for other servers" {
    const t = std.testing;
    var f: Fetch = .init(t.allocator, t.io);
    for (0..most) |_| _ = try f.enter(0);
    try t.expectError(error.Busy, f.enter(0));
    // That doesn't matter to those that strangers chose, and one site can't take all of theirs.
    for (0..most_each) |_| _ = try f.enter(1);
    try t.expectError(error.Busy, f.enter(1));
    for (most_each..most_strangers) |i| _ = try f.enter(i * 2 + 1);
    try t.expectError(error.Busy, f.enter(99));
    f.leave(1, 0);
    try t.expectEqual(0, try f.enter(99));
    f.leave(0, 0);
    _ = try f.enter(0);
}
