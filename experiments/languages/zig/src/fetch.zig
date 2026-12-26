//! Requests to other servers: the sign-in provider, and programs that are known by a web address.
const std = @import("std");
const Io = std.Io;
const net = Io.net;
const rules = @import("rules.zig");
const Address = @import("network.zig").Address;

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
    /// Where it is, when that is somewhere else.
    location: []const u8 = "",
};

pub const Fetch = struct {
    client: std.http.Client,

    pub fn init(gpa: std.mem.Allocator, io: Io) Fetch {
        return .{ .client = .{ .allocator = gpa, .io = io } };
    }

    const Job = struct {
        client: *std.http.Client,
        a: std.mem.Allocator,
        ask: Ask,
        done: Io.Event = .unset,

        fn run(j: *Job) anyerror!Answer {
            defer j.done.set(j.client.io);
            // Nothing is read past the limit.
            const room = try j.a.alloc(u8, j.ask.limit);
            var out: Io.Writer = .fixed(room);
            const uri: std.Uri = try .parse(j.ask.url);
            var given: ?*std.http.Client.Connection = null;
            if (j.ask.stranger) given = try public(j.client, j.a, uri);
            const method: std.http.Method = if (j.ask.form != null) .POST else .GET;
            const headers = [_]std.http.Header{ .{ .name = "accept", .value = j.ask.accept }, .{ .name = "origin", .value = j.ask.origin } };
            var request = try j.client.request(method, uri, .{
                .connection = given,
                .redirect_behavior = if (j.ask.stranger or j.ask.form != null) .not_allowed else if (j.ask.follow) @fromBackingInt(3) else .unhandled,
                .keep_alive = false,
                .headers = .{
                    .accept_encoding = .omit,
                    .user_agent = .{ .override = "boardie" },
                    .authorization = if (j.ask.authorization) |x| .{ .override = x } else .omit,
                    .content_type = if (j.ask.form != null) .{ .override = "application/x-www-form-urlencoded" } else .omit,
                },
                .extra_headers = headers[0..if (j.ask.origin.len > 0) 2 else 1],
            });
            defer request.deinit();
            if (j.ask.form) |form| try request.sendBodyComplete(try j.a.dupe(u8, form)) else try request.sendBodiless();
            var redirects: [4096]u8 = undefined;
            var response = try request.receiveHead(&redirects);
            const status = @backingInt(response.head.status);
            // What the head holds is gone once the rest is read.
            var allows: []const u8 = "";
            const location = if (response.head.location) |l| try j.a.dupe(u8, l) else "";
            var lines = std.mem.splitSequence(u8, response.head.bytes, "\r\n");
            while (lines.next()) |line| {
                const colon = std.mem.findScalar(u8, line, ':') orelse continue;
                if (std.ascii.eqlIgnoreCase(line[0..colon], "access-control-allow-origin")) allows = try j.a.dupe(u8, std.mem.trim(u8, line[colon + 1 ..], " \t"));
            }
            var transfer: [1024]u8 = undefined;
            _ = response.reader(&transfer).streamRemaining(&out) catch |e| return if (e == error.WriteFailed) error.TooLarge else e;
            return .{ .status = status, .body = out.buffered(), .allows = allows, .location = location };
        }

        /// Connects to the server of an address, unless that is inside a network. The name is only
        /// looked up once, so it can't lead somewhere else after the check.
        fn public(client: *std.http.Client, a: std.mem.Allocator, uri: std.Uri) !*std.http.Client.Connection {
            const io = client.io;
            var b: [net.HostName.max_len]u8 = undefined;
            const host: net.HostName = .{ .bytes = try a.dupe(u8, (try net.HostName.fromUri(uri, &b)).bytes) };
            const tls = std.mem.eql(u8, uri.scheme, "https");
            const port = uri.port orelse @as(u16, if (tls) 443 else 80);
            var room: [16]net.HostName.LookupResult = undefined;
            var found: Io.Queue(net.HostName.LookupResult) = .init(&room);
            try host.lookup(io, &found, .{ .port = port });
            var to: ?Address = null;
            while (found.getOneUncancelable(io)) |x| switch (x) {
                .address => |ip| {
                    const address: Address = .from(ip);
                    if (address.private()) return error.InsideANetwork;
                    if (to == null) to = address;
                },
                .canonical_name => {},
            } else |_| {}
            const at = try std.fmt.allocPrint(a, "{f}", .{to orelse return error.NoAddress});
            return client.connectTcpOptions(.{ .host = .{ .bytes = at }, .port = port, .protocol = if (tls) .tls else .plain, .proxied_host = host, .proxied_port = port });
        }
    };

    /// Asks, and waits a limited time for the whole answer.
    pub fn get(f: *Fetch, r: *rules.Request, ask: Ask) !Answer {
        var job: Job = .{ .client = &f.client, .a = r.a, .ask = ask };
        var future = try r.io.concurrent(Job.run, .{&job});
        job.done.waitTimeout(r.io, .{ .duration = .{ .raw = .fromSeconds(ask.seconds), .clock = .awake } }) catch {};
        // Stops it when it is still busy.
        return future.cancel(r.io);
    }
};
