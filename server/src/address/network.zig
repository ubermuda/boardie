//! Where a request comes from. It decides which visits count as local, and when in doubt they don't.
const std = @import("std");
const net = std.Io.net;
const ascii = std.ascii;

/// An address. One of IPv4 is written as IPv6, so there is one form to compare.
pub const Address = struct {
    b: [16]u8,

    const v4_prefix = @as([10]u8, @splat(0)) ++ [_]u8{ 0xff, 0xff };

    pub fn v4(b: [4]u8) Address {
        return .{ .b = v4_prefix ++ b };
    }

    pub fn from(a: net.IpAddress) Address {
        return switch (a) {
            .ip4 => |x| .v4(x.bytes),
            .ip6 => |x| .{ .b = x.bytes },
        };
    }

    pub fn parse(s: []const u8) ?Address {
        if (net.Ip4Address.parse(s, 0)) |x| return .v4(x.bytes) else |_| {}
        const zone = std.mem.findScalar(u8, s, '%') orelse s.len;
        const x = net.Ip6Address.parse(s[0..zone], 0) catch return null;
        return .{ .b = x.bytes };
    }

    pub fn four(a: Address) ?[4]u8 {
        return if (std.mem.startsWith(u8, &a.b, &v4_prefix)) a.b[12..16].* else null;
    }

    pub fn eql(a: Address, b: Address) bool {
        return std.mem.eql(u8, &a.b, &b.b);
    }

    fn near(a: Address) bool {
        if (a.four()) |x| return switch (x[0]) {
            10, 127 => true,
            172 => x[1] & 0xf0 == 16,
            192 => x[1] == 168,
            169 => x[1] == 254,
            else => false,
        };
        // fc00::/7, fe80::/10, and ::1
        return a.b[0] & 0xfe == 0xfc or (a.b[0] == 0xfe and a.b[1] & 0xc0 == 0x80) or
            (std.mem.allEqual(u8, a.b[0..15], 0) and a.b[15] == 1);
    }

    pub fn loopback(a: Address) bool {
        if (a.four()) |x| return x[0] == 127;
        return std.mem.allEqual(u8, a.b[0..15], 0) and a.b[15] == 1;
    }

    /// Whether it is no ordinary address on the internet: inside a network, this machine, or kept for
    /// something else, such as forms of IPv6 that lead to IPv4. The list is that of the Go server's library.
    pub fn special(a: Address) bool {
        const all = if (a.four() != null) &[_][]const u8{
            "0.0.0.0/8",       "10.0.0.0/8",    "100.64.0.0/10",   "127.0.0.0/8",     "169.254.0.0/16", "172.16.0.0/12",
            "192.0.0.0/24",    "192.0.2.0/24",  "192.31.196.0/24", "192.52.193.0/24", "192.88.99.0/24", "192.168.0.0/16",
            "192.175.48.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",  "224.0.0.0/4",    "240.0.0.0/4",
        } else &[_][]const u8{
            "::/96",     "64:ff9b::/96",      "64:ff9b:1::/48", "100::/64",  "100:0:0:1::/64", "2001::/23", "2001:db8::/32",
            "2002::/16", "2620:4f:8000::/48", "3fff::/20",      "5f00::/16", "fc00::/7",       "fe80::/10", "fec0::/10",
            "ff00::/8",
        };
        for (all) |x| if (Range.parse(x).?.has(a)) return true;
        return false;
    }

    /// What visitors are counted by: one connection to the internet often has a whole /64 of IPv6.
    pub fn counted(a: Address, out: *[32]u8) []const u8 {
        var b = a.b;
        if (a.four() == null) @memset(b[8..], 0);
        out.* = std.fmt.bytesToHex(b, .lower);
        return out;
    }

    pub fn format(a: Address, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (a.four()) |x| return w.print("{d}.{d}.{d}.{d}", .{ x[0], x[1], x[2], x[3] });
        try (net.Ip6Address.Unresolved{ .bytes = a.b, .interface_name = null }).format(w);
    }
};

pub const Range = struct {
    a: Address,
    bits: u8,

    pub fn parse(s: []const u8) ?Range {
        const slash = std.mem.findScalar(u8, s, '/') orelse s.len;
        const a = Address.parse(s[0..slash]) orelse return null;
        const before: u8 = if (a.four() != null and std.mem.findScalar(u8, s, ':') == null) 96 else 0;
        if (slash == s.len) return .{ .a = a, .bits = 128 };
        const bits = std.fmt.parseInt(u8, s[slash + 1 ..], 10) catch return null;
        return if (bits > 128 - before) null else .{ .a = a, .bits = before + bits };
    }

    pub fn has(r: Range, a: Address) bool {
        const x, const y = .{ std.mem.readInt(u128, &r.a.b, .big), std.mem.readInt(u128, &a.b, .big) };
        return r.bits == 0 or (x ^ y) >> @intCast(128 - @as(u16, r.bits)) == 0;
    }
};

/// The site that an address belongs to, as whoever has the domain can make up any name in it. It is a
/// guess, without the list of all endings: sites that share one count as the same.
pub fn site(url: []const u8) []const u8 {
    const uri = std.Uri.parse(url) catch return url;
    const host = std.mem.trimEnd(u8, switch (uri.host orelse return url) {
        inline else => |s| s,
    }, ".");
    if (Address.parse(host) != null or std.mem.startsWith(u8, host, "[")) return host;
    var parts = std.mem.splitBackwardsScalar(u8, host, '.');
    const last = parts.next().?;
    const second = parts.next() orelse return host;
    // Such as co.uk.
    if (last.len == 2 and second.len <= 3) _ = parts.next();
    const before = parts.rest().len;
    return if (before == 0) host else host[before + 1 ..];
}

pub const Reason = enum { outside, proxy, hidden, address };

/// What the rules below look at in a request.
pub const Visit = struct {
    peer: Address,
    host: []const u8,
    forwarded_for: []const u8,
    /// Whether anything says that the request was passed on.
    forwarded: bool,
};

pub const Network = struct {
    https: bool,
    host: []const u8,
    hostname: []const u8,
    proxies: []const Range,
    /// The container's own gateways. Docker can hide visitors behind them.
    gateways: []const Address,

    fn trusted(n: Network, a: Address) bool {
        for (n.proxies) |p| if (p.has(a)) return true;
        return false;
    }

    /// The visitor's address, and whether that is sure. If not, it could be that of something in between.
    pub fn client(n: Network, v: Visit) struct { Address, bool } {
        if (!n.trusted(v.peer)) return .{ v.peer, !v.forwarded };
        // Each proxy adds the address it saw at the end, so the last one that is not a proxy of
        // ours is the visitor. Anything before it could be made up.
        var hops = std.mem.splitBackwardsScalar(u8, v.forwarded_for, ',');
        while (hops.next()) |hop| {
            const a = Address.parse(std.mem.trim(u8, hop, " \t")) orelse return .{ v.peer, false };
            if (!n.trusted(a)) return .{ a, true };
        }
        return .{ v.peer, false };
    }

    /// Whether it came through a proxy that isn't listed, or one that doesn't say who its visitors are.
    pub fn unknownProxy(n: Network, v: Visit) bool {
        if (n.trusted(v.peer)) return !n.client(v)[1];
        return v.forwarded or n.https;
    }

    /// Why a visit doesn't count as local, or null when it does.
    pub fn notLocal(n: Network, v: Visit) ?Reason {
        if (n.unknownProxy(v)) return .proxy;
        const a = n.client(v)[0];
        if (!a.near()) return .outside;
        // A page elsewhere can point its own name at this server. The name in the request gives
        // that away.
        if (!n.ownHost(v.host)) return .address;
        // Last, because the owner can choose to count these as local. Nothing else may be wrong
        // with them then.
        for (n.gateways) |g| if (g.eql(a)) return .hidden;
        if (n.gateways.len > 0 and hides(a)) return .hidden;
        return null;
    }

    fn ownHost(n: Network, host: []const u8) bool {
        const name = withoutPort(host);
        return ascii.eqlIgnoreCase(host, n.host) or ascii.eqlIgnoreCase(name, n.hostname) or
            ascii.eqlIgnoreCase(name, "localhost") or Address.parse(name) != null;
    }
};

/// Whether an address is one that Docker puts in place of others: the first address of one of its own
/// networks, or 192.168.65.1 in Docker Desktop. It can be on another network than this container, so
/// gateways doesn't have it.
fn hides(a: Address) bool {
    if (a.eql(.v4(.{ 192, 168, 65, 1 }))) return true;
    for (17..32) |i| if (a.eql(.v4(.{ 172, @intCast(i), 0, 1 }))) return true;
    return false;
}

pub fn withoutPort(host: []const u8) []const u8 {
    if (host.len > 0 and host[0] == '[') return host[1 .. std.mem.findScalar(u8, host, ']') orelse host.len];
    const colon = std.mem.findScalar(u8, host, ':') orelse return host;
    // More than one is an address without brackets.
    return if (std.mem.findScalarPos(u8, host, colon + 1, ':') == null) host[0..colon] else host;
}

/// The default gateways on Linux. In a container, connections that seem to come from one may come
/// from anywhere.
pub fn gateways(a: std.mem.Allocator, io: std.Io) ![]const Address {
    var out: std.ArrayList(Address) = .empty;
    // A file is missing when the system doesn't have that kind of network.
    const v4 = readProc(a, io, "/proc/net/route") catch "";
    const v6 = readProc(a, io, "/proc/net/ipv6_route") catch "";
    try gateways4(a, &out, v4);
    try gateways6(a, &out, v6);
    return out.items;
}

/// Linux says that these files have a size of 0, so readFileAlloc would find nothing in them.
fn readProc(a: std.mem.Allocator, io: std.Io, path: []const u8) ![]const u8 {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var reader = file.readerStreaming(io, &.{});
    return reader.interface.allocRemaining(a, .limited(1 << 20));
}

/// Lines with an interface, a destination, and a gateway. The bytes of an address are in reverse order.
fn gateways4(a: std.mem.Allocator, out: *std.ArrayList(Address), routes: []const u8) !void {
    var lines = std.mem.splitScalar(u8, routes, '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeAny(u8, line, " \t");
        _ = f.next() orelse continue;
        if (!std.mem.eql(u8, f.next() orelse continue, "00000000")) continue;
        var ip: [4]u8 = undefined;
        const got = std.fmt.hexToBytes(&ip, f.next() orelse continue) catch continue;
        if (got.len != 4 or std.mem.allEqual(u8, &ip, 0)) continue;
        std.mem.reverse(u8, &ip);
        try out.append(a, .v4(ip));
    }
}

/// Lines with a destination, a source, each with the length of its prefix, and a gateway.
fn gateways6(a: std.mem.Allocator, out: *std.ArrayList(Address), routes: []const u8) !void {
    var lines = std.mem.splitScalar(u8, routes, '\n');
    while (lines.next()) |line| {
        var f = std.mem.tokenizeAny(u8, line, " \t");
        if (std.mem.trim(u8, f.next() orelse continue, "0").len > 0) continue;
        if (!std.mem.eql(u8, f.next() orelse continue, "00")) continue;
        _ = f.next();
        _ = f.next();
        var ip: [16]u8 = undefined;
        const got = std.fmt.hexToBytes(&ip, f.next() orelse continue) catch continue;
        if (got.len != 16 or std.mem.allEqual(u8, &ip, 0)) continue;
        try out.append(a, .{ .b = ip });
    }
}

test "who counts as local" {
    const t = std.testing;
    const proxies = [_]Range{Range.parse("127.0.0.1").?};
    const n: Network = .{ .https = true, .host = "boardie.example.com", .hostname = "boardie.example.com", .proxies = &proxies, .gateways = &.{Address.parse("172.30.0.1").?} };
    const visit = struct {
        fn f(from: []const u8, host: []const u8) Visit {
            return .{ .peer = .v4(.{ 127, 0, 0, 1 }), .host = host, .forwarded_for = from, .forwarded = from.len > 0 };
        }
    }.f;
    try t.expectEqual(null, n.notLocal(visit("192.168.1.20", "boardie.example.com")));
    try t.expectEqual(null, n.notLocal(visit("203.0.113.7, 192.168.1.20", "192.168.1.2:8080")));
    try t.expectEqual(null, n.notLocal(visit("fd4d:7c1e::20", "localhost")));
    try t.expectEqual(.outside, n.notLocal(visit("192.168.1.20, 203.0.113.7", "boardie.example.com")).?);
    try t.expectEqual(.address, n.notLocal(visit("192.168.1.20", "evil.example")).?);
    try t.expectEqual(.hidden, n.notLocal(visit("172.30.0.1", "[::1]:80")).?);
    for ([_][]const u8{ "172.17.0.1", "172.31.0.1", "192.168.65.1" }) |a| try t.expectEqual(.hidden, n.notLocal(visit(a, "localhost")).?);
    for ([_][]const u8{ "192.168.1.1", "10.0.0.1", "172.16.0.1", "172.20.0.5" }) |a| try t.expectEqual(null, n.notLocal(visit(a, "localhost")));
    try t.expectEqual(.proxy, n.notLocal(visit("", "localhost")).?);
    try t.expectEqual(.proxy, n.notLocal(visit("nonsense", "localhost")).?);
    try t.expect(Range.parse("10.0.0.0/8").?.has(Address.parse("10.9.8.7").?));
    try t.expect(!Range.parse("10.0.0.0/8").?.has(Address.parse("11.0.0.1").?));
    try t.expect(Range.parse("::/0").?.has(Address.parse("2001:db8::1").?));
}

test "the first address of a Docker network, without a proxy" {
    const t = std.testing;
    var n: Network = .{ .https = false, .host = "localhost:8080", .hostname = "localhost", .proxies = &.{}, .gateways = &.{Address.parse("192.168.80.1").?} };
    const direct = struct {
        fn f(from: []const u8) Visit {
            return .{ .peer = Address.parse(from).?, .host = "192.168.1.5:8080", .forwarded_for = "", .forwarded = false };
        }
    }.f;
    for ([_][]const u8{ "192.168.80.1", "192.168.65.1", "172.18.0.1" }) |a| try t.expectEqual(.hidden, n.notLocal(direct(a)).?);
    for ([_][]const u8{ "192.168.1.20", "192.168.65.2", "192.168.80.3", "172.18.0.2" }) |a| try t.expectEqual(null, n.notLocal(direct(a)));
    // BOARDIE_ONLY_LOCAL
    n.gateways = &.{};
    for ([_][]const u8{ "192.168.80.1", "192.168.65.1" }) |a| try t.expectEqual(null, n.notLocal(direct(a)));
}

test "the real list of routes is read" {
    const a = std.testing.allocator;
    const routes = try readProc(a, std.testing.io, "/proc/net/route");
    defer a.free(routes);
    try std.testing.expect(std.mem.startsWith(u8, routes, "Iface"));
}

test "gateways" {
    const a = std.testing.allocator;
    var out: std.ArrayList(Address) = .empty;
    defer out.deinit(a);
    try gateways4(a, &out, "Iface\tDestination\tGateway\neth0\t00000000\t01001EAC\t0003\neth0\t00001EAC\t00000000\t0001\n");
    try gateways6(a, &out, "00000000000000000000000000000000 00 00000000000000000000000000000000 00 fd4d7c1e000000000000000000000001 00000400\n");
    try std.testing.expectEqual(2, out.items.len);
    try std.testing.expect(out.items[0].eql(Address.parse("172.30.0.1").?));
    try std.testing.expect(out.items[1].eql(Address.parse("fd4d:7c1e::1").?));
}

test "addresses that strangers can't choose" {
    const t = std.testing;
    for ([_][]const u8{
        "0.0.0.0",         "10.1.2.3",        "100.64.0.1",         "127.0.0.1",       "169.254.169.254", "172.31.0.1",   "192.0.0.8",
        "192.0.2.1",       "192.31.196.1",    "192.52.193.1",       "192.88.99.1",     "192.168.1.1",     "192.175.48.1", "198.19.0.1",
        "198.51.100.1",    "203.0.113.1",     "224.0.0.1",          "255.255.255.255", "::",              "::1",          "::7f00:2",
        "::ffff:10.1.2.3", "64:ff9b::7f00:1", "64:ff9b:1::a01:203", "100::1",          "2001::1",         "2001:db8::1",  "2002:a01:203::1",
        "3fff::1",         "5f00::1",         "fd00::1",            "fe80::1",         "fec0::1",         "ff02::1",
    }) |s| t.expect(Address.parse(s).?.special()) catch |e| {
        std.debug.print("{s}\n", .{s});
        return e;
    };
    for ([_][]const u8{ "93.184.216.34", "1.1.1.1", "100.128.0.1", "172.32.0.1", "192.0.1.1", "198.20.0.1", "::ffff:1.1.1.1", "2606:4700::1111", "2a00:1450::1", "2003::1" }) |s| try t.expect(!Address.parse(s).?.special());
}

test site {
    const t = std.testing;
    for ([_][2][]const u8{
        .{ "https://agent.example/c.json", "agent.example" },
        .{ "https://a.b.agent.example:8443/c.json", "agent.example" },
        .{ "https://a.b.agent.example./c.json", "agent.example" },
        .{ "https://a.b.co.uk/x", "b.co.uk" },
        .{ "https://co.uk/x", "co.uk" },
        .{ "https://localhost/x", "localhost" },
        .{ "https://93.184.216.34/x", "93.184.216.34" },
        .{ "https://[2606:4700::1]/x", "[2606:4700::1]" },
    }) |x| try t.expectEqualStrings(x[1], site(x[0]));
}

test "TestGateways" {
    const a = std.testing.allocator;
    var out: std.ArrayList(Address) = .empty;
    defer out.deinit(a);
    try gateways4(a, &out, "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\neth0\t00000000\t010011AC\t0003\t0\t0\t0\t00000000\t0\t0\t0\neth0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0\n");
    try std.testing.expectEqual(1, out.items.len);
    try std.testing.expect(out.items[0].eql(Address.parse("172.17.0.1").?));
    out.clearRetainingCapacity();
    try gateways6(a, &out, "fd4d7c1e2a3b00010000000000000000 40 00000000000000000000000000000000 00 00000000000000000000000000000000 00000100 00000001 00000000 00000001     eth0\nfe800000000000000000000000000000 40 00000000000000000000000000000000 00 00000000000000000000000000000000 00000100 00000001 00000000 00000001     eth0\n00000000000000000000000000000000 00 00000000000000000000000000000000 00 fd4d7c1e2a3b00010000000000000001 00000400 00000001 00000000 00000003     eth0\n00000000000000000000000000000000 00 00000000000000000000000000000000 00 00000000000000000000000000000000 ffffffff 00000001 00000000 00200200       lo\n");
    try std.testing.expectEqual(1, out.items.len);
    try std.testing.expect(out.items[0].eql(Address.parse("fd4d:7c1e:2a3b:1::1").?));
    out.clearRetainingCapacity();
    try gateways4(a, &out, "");
    try gateways6(a, &out, "");
    try std.testing.expectEqual(0, out.items.len);
}
