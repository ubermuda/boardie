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

    fn four(a: Address) ?[4]u8 {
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

    /// Whether it is inside a network that others can't see, this machine, or nothing at all.
    pub fn private(a: Address) bool {
        if (a.near() or std.mem.allEqual(u8, &a.b, 0)) return true;
        const x = a.four() orelse return a.b[0] == 0xff;
        return x[0] == 0 or x[0] >= 224 or (x[0] == 100 and x[1] & 0xc0 == 64);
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

    fn has(r: Range, a: Address) bool {
        const x, const y = .{ std.mem.readInt(u128, &r.a.b, .big), std.mem.readInt(u128, &a.b, .big) };
        return r.bits == 0 or (x ^ y) >> @intCast(128 - @as(u16, r.bits)) == 0;
    }
};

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
        return null;
    }

    fn ownHost(n: Network, host: []const u8) bool {
        const name = withoutPort(host);
        return ascii.eqlIgnoreCase(host, n.host) or ascii.eqlIgnoreCase(name, n.hostname) or
            ascii.eqlIgnoreCase(name, "localhost") or Address.parse(name) != null;
    }
};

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
    const v4 = std.Io.Dir.cwd().readFileAlloc(io, "/proc/net/route", a, .limited(1 << 20)) catch "";
    const v6 = std.Io.Dir.cwd().readFileAlloc(io, "/proc/net/ipv6_route", a, .limited(1 << 20)) catch "";
    try gateways4(a, &out, v4);
    try gateways6(a, &out, v6);
    return out.items;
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
    try t.expectEqual(.proxy, n.notLocal(visit("", "localhost")).?);
    try t.expectEqual(.proxy, n.notLocal(visit("nonsense", "localhost")).?);
    try t.expect(Range.parse("10.0.0.0/8").?.has(Address.parse("10.9.8.7").?));
    try t.expect(!Range.parse("10.0.0.0/8").?.has(Address.parse("11.0.0.1").?));
    try t.expect(Range.parse("::/0").?.has(Address.parse("2001:db8::1").?));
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
