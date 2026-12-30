//! How a request reaches Boardie: which certificates count, which proxy it goes through, and where a
//! redirect may send it. Zig's own support for proxies sends https requests to them unencrypted, key
//! included, so this makes the tunnel itself.
const std = @import("std");
const os = @import("builtin").os.tag;
const c = @import("main.zig");
const S = c.S;
const Io = std.Io;
const Uri = std.Uri;
const Client = std.http.Client;
const HostName = Io.net.HostName;
const cat = c.cat;
const eq = c.eq;
const same = std.ascii.eqlIgnoreCase;

var direct: *const Io.VTable = undefined;
var tunneling: Io.VTable = undefined;
/// The request that opens a tunnel, while a connection to the proxy is made.
var opening: S = "";
/// Why the proxy didn't open one.
var refusal: S = "";

pub fn init() void {
    direct = c.io.vtable;
    tunneling = direct.*;
    tunneling.netConnectIp = connectIp;
    c.http.io = .{ .userdata = c.io.userdata, .vtable = &tunneling };
}

/// Opens a connection for a request to an address, or takes one that is still open.
pub fn connect(uri: Uri) !*Client.Connection {
    const secure = eq(uri.scheme, "https");
    var name: [HostName.max_len]u8 = undefined;
    const host = HostName.fromUri(uri, &name) catch return c.fail(2, "\"{s}\" isn't an address that can be reached.", .{hostOf(uri)});
    const port = portOf(uri);
    if (secure) try trust();
    const way = if (secure) "HTTPS_PROXY" else "HTTP_PROXY";
    const proxy = try proxyFor(way, host.bytes, port) orelse
        return c.http.connectTcp(host, port, if (secure) .tls else .plain) catch |err| return failed(uri, err);
    if (!secure) {
        const connection = c.http.connectTcp(proxy.host, proxy.port, .plain) catch |err| return gone(way, err);
        connection.proxied = true;
        c.http.http_proxy = proxy;
        return connection;
    }
    const to = c.fmt("{s}:{d}", .{ host.bytes, port });
    const password = if (proxy.authorization) |x| cat(&.{ "Proxy-Authorization: ", x, "\r\n" }) else "";
    refusal = "";
    opening = cat(&.{ "CONNECT ", to, " HTTP/1.1\r\nHost: ", to, "\r\n", password, "\r\n" });
    defer opening = "";
    return c.http.connectTcpOptions(.{ .host = proxy.host, .port = proxy.port, .protocol = .tls, .proxied_host = host, .proxied_port = port }) catch |err| {
        if (refusal.len > 0) return c.fail(1, "The proxy in {s} doesn't connect to {s}: {s}", .{ way, to, refusal });
        return if (err == error.TlsInitializationFailed) failed(uri, err) else gone(way, err);
    };
}
fn gone(way: S, err: anyerror) anyerror {
    if (err == error.Canceled) return err;
    return c.fail(1, "The proxy in {s} can't be reached: {s}", .{ way, @errorName(err) });
}
fn failed(uri: Uri, err: anyerror) anyerror {
    if (err == error.Canceled) return err;
    const at = origin(uri);
    if (err == error.TlsInitializationFailed) return c.fail(1, "{s} can't be reached securely. Its certificate has to be for that address, and trusted by this computer.", .{at});
    return c.fail(1, "{s} can't be reached: {s}", .{ at, @errorName(err) });
}

/// Connects, and opens the tunnel before anything else is said.
fn connectIp(userdata: ?*anyopaque, address: *const Io.net.IpAddress, options: Io.net.IpAddress.ConnectOptions) Io.net.IpAddress.ConnectError!Io.net.Socket {
    const socket = try direct.netConnectIp(userdata, address, options);
    if (opening.len == 0) return socket;
    const stream = Io.net.Stream{ .socket = socket };
    errdefer stream.close(c.io);
    const Result = union(enum) { answer: anyerror!S, timeout: void };
    var buf: [2]Result = undefined;
    var race = Io.Select(Result).init(c.io, &buf);
    defer race.cancelDiscard();
    race.concurrent(.timeout, wait, .{}) catch return error.SystemResources;
    race.concurrent(.answer, tunnel, .{stream}) catch return error.SystemResources;
    refusal = switch (try race.await()) {
        .timeout => "it took too long to answer",
        .answer => |said| said catch |err| if (err == error.Canceled) return error.Canceled else "it ended the connection",
    };
    if (refusal.len > 0) return error.ConnectionRefused;
    return socket;
}
fn wait() void {
    Io.sleep(c.io, .fromMilliseconds(60000), .awake) catch {};
}
/// Asks for the tunnel. What comes back is empty, or the proxy's reason against it.
fn tunnel(stream: Io.net.Stream) anyerror!S {
    var writer = stream.writer(c.io, &.{});
    try writer.interface.writeAll(opening);
    try writer.interface.flush();
    // A byte at a time, because what follows the empty line belongs to the tunnel.
    var one: [1]u8 = undefined;
    var reader = stream.reader(c.io, &one);
    var head: [16384]u8 = undefined;
    var n: usize = 0;
    while (!std.mem.endsWith(u8, head[0..n], "\r\n\r\n")) : (n += 1) {
        if (n == head.len) return error.HeadTooLong;
        head[n] = try reader.interface.takeByte();
    }
    const first = std.mem.sliceTo(head[0..n], '\r');
    const status = if (std.mem.findScalar(u8, first, ' ')) |at| first[at + 1 ..] else return error.NotHttp;
    if (!std.mem.startsWith(u8, first, "HTTP/1.")) return error.NotHttp;
    return if (status.len >= 3 and status[0] == '2') "" else if (status.len == 0) "it gave no reason" else c.a.dupe(u8, status);
}

/// The proxy for an address, from HTTPS_PROXY, HTTP_PROXY, and NO_PROXY, in capitals or not.
fn proxyFor(way: S, host: S, port: u16) !?*Client.Proxy {
    const raw = variable(way);
    if (raw.len == 0 or local(host) or without(variable("NO_PROXY"), host, port)) return null;
    // The value can have a password in it, so it isn't repeated.
    const uri = Uri.parse(if (std.mem.find(u8, raw, "://") == null) cat(&.{ "http://", raw }) else raw) catch return c.fail(2, "{s} isn't an address.", .{way});
    if (!same(uri.scheme, "http")) return c.fail(2, "{s} has to start with http://. Other kinds of proxies don't work here.", .{way});
    var name: [HostName.max_len]u8 = undefined;
    const proxy = HostName.fromUri(uri, &name) catch return c.fail(2, "{s} isn't an address.", .{way});
    const out = try c.a.create(Client.Proxy);
    out.* = .{ .protocol = .plain, .host = .{ .bytes = try c.a.dupe(u8, proxy.bytes) }, .port = uri.port orelse 80, .supports_connect = false, .authorization = null };
    if (uri.user) |user| {
        const text = cat(&.{ try user.toRawMaybeAlloc(c.a), ":", if (uri.password) |p| try p.toRawMaybeAlloc(c.a) else "" });
        out.authorization = c.fmt("Basic {b64}", .{text});
    }
    return out;
}
fn variable(name: S) S {
    var lower: [16]u8 = undefined;
    return c.trim(c.first(c.env.get(name) orelse "", c.env.get(std.ascii.lowerString(&lower, name)) orelse ""));
}
fn local(host: S) bool {
    if (same(host, "localhost")) return true;
    const ip = Io.net.IpAddress.parse(host, 0) catch return false;
    return switch (ip) {
        .ip4 => |x| x.bytes[0] == 127,
        .ip6 => |x| std.mem.readInt(u128, &x.bytes, .big) == 1,
    };
}
/// Whether NO_PROXY lists a host: by name with all below it, with a dot in front for only those below
/// it, by address, by a range such as 10.0.0.0/8, each also with a port, or * for all.
fn without(all: S, host: S, port: u16) bool {
    const ip: ?Io.net.IpAddress = Io.net.IpAddress.parse(host, 0) catch null;
    var parts = std.mem.splitScalar(u8, all, ',');
    while (parts.next()) |part| {
        var entry = c.trim(part);
        if (entry.len == 0) continue;
        if (eq(entry, "*")) return true;
        if (std.mem.findScalar(u8, entry, '/')) |slash| {
            const range = Io.net.IpAddress.parse(entry[0..slash], 0) catch continue;
            const bits = std.fmt.parseInt(u8, entry[slash + 1 ..], 10) catch continue;
            if (ip) |x| if (inside(x, range, bits)) return true;
            continue;
        }
        if (std.mem.countScalar(u8, entry, ':') == 1 or entry[0] == '[') if (std.mem.findScalarLast(u8, entry, ':')) |at| {
            if (std.fmt.parseInt(u16, entry[at + 1 ..], 10)) |p| {
                if (p != port) continue;
                entry = entry[0..at];
            } else |_| {}
        };
        entry = std.mem.trim(u8, entry, "[]");
        if (Io.net.IpAddress.parse(entry, 0)) |x| {
            if (ip) |y| if (inside(y, x, 128)) return true;
            continue;
        } else |_| {}
        if (std.mem.startsWith(u8, entry, "*.")) entry = entry[1..];
        if (entry.len == 0) continue;
        if (entry[0] != '.' and same(host, entry)) return true;
        const below = if (entry[0] == '.') entry else cat(&.{ ".", entry });
        if (host.len > below.len and same(host[host.len - below.len ..], below)) return true;
    }
    return false;
}
fn inside(ip: Io.net.IpAddress, range: Io.net.IpAddress, bits: u8) bool {
    switch (ip) {
        .ip4 => |x| return range == .ip4 and starts(&x.bytes, &range.ip4.bytes, bits),
        .ip6 => |x| return range == .ip6 and starts(&x.bytes, &range.ip6.bytes, bits),
    }
}
fn starts(x: S, y: S, bits: u8) bool {
    for (x, y, 0..) |i, j, n| {
        const left = @as(usize, bits) -| n * 8;
        if (left == 0) return true;
        const mask: u8 = if (left >= 8) 255 else ~(@as(u8, 255) >> @intCast(left));
        if (i & mask != j & mask) return false;
    }
    return true;
}

/// Reads the certificates that this computer trusts. SSL_CERT_FILE and SSL_CERT_DIR name others, which
/// take the place of the computer's own on Linux, and are added to them on macOS and Windows.
fn trust() !void {
    if (c.http.now != null) return;
    const gpa = c.http.allocator;
    const now = Io.Clock.real.now(c.io);
    const file = c.env.get("SSL_CERT_FILE") orelse "";
    const dirs = c.env.get("SSL_CERT_DIR") orelse "";
    var bundle: std.crypto.Certificate.Bundle = .empty;
    errdefer bundle.deinit(gpa);
    if (file.len == 0 or os == .macos or os == .windows) bundle.rescan(gpa, c.io, now) catch |err| {
        if (err == error.Canceled) return err;
        if (file.len + dirs.len == 0) return c.fail(1, "The certificates that this computer trusts can't be read: {s}", .{@errorName(err)});
    };
    const cwd = Io.Dir.cwd();
    if (file.len > 0) bundle.addCertsFromFilePath(gpa, c.io, now, cwd, file) catch |err| {
        if (dirs.len == 0) return c.fail(1, "{s} in SSL_CERT_FILE can't be read: {s}", .{ file, @errorName(err) });
    };
    var each = std.mem.tokenizeScalar(u8, dirs, std.fs.path.delimiter);
    while (each.next()) |dir| bundle.addCertsFromDirPath(gpa, c.io, cwd, dir) catch |err| if (err == error.Canceled) return err;
    c.http.ca_bundle = bundle;
    c.http.now = now;
}

fn hostOf(uri: Uri) S {
    return (uri.host orelse return "").toRawMaybeAlloc(c.a) catch @panic("out of memory");
}
fn portOf(uri: Uri) u16 {
    return uri.port orelse if (eq(uri.scheme, "https")) 443 else 80;
}
/// An address without its path.
pub fn origin(uri: Uri) S {
    return if (uri.port) |p| c.fmt("{s}://{s}:{d}", .{ uri.scheme, hostOf(uri), p }) else cat(&.{ uri.scheme, "://", hostOf(uri) });
}

/// Where a redirect leads, or null when what is sent, such as the key, may not go there: only to the
/// same address, or from http to https on the same host.
pub fn follow(from: Uri, location: S) ?Uri {
    if (location.len == 0 or location.len > 8192) return null;
    const room = c.a.alloc(u8, 32768) catch @panic("out of memory");
    @memcpy(room[0..location.len], location);
    var rest: []u8 = room;
    var to = from.resolveInPlace(location.len, &rest) catch return null;
    if (same(to.scheme, "https")) to.scheme = "https" else if (same(to.scheme, "http")) to.scheme = "http" else return null;
    if (to.user != null or to.password != null or to.host == null or !same(hostOf(from), hostOf(to))) return null;
    if (!eq(from.scheme, to.scheme)) return if (eq(to.scheme, "https")) to else null;
    return if (portOf(from) == portOf(to)) to else null;
}

test "a redirect stays on the host, and never leaves https" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    c.a = arena.allocator();
    const http = try Uri.parse("http://boardie.example.com/api/v1/boards?x=1");
    const https = try Uri.parse("https://boardie.example.com/api/v1/boards");
    for ([_]S{ "https://boardie.example.com/api/v1/boards?x=1", "HTTPS://Boardie.example.com:8443/x", "http://boardie.example.com:80/x", "/x", "x?y", "//boardie.example.com/x" }) |s| try std.testing.expect(follow(http, s) != null);
    for ([_]S{ "", "https://other.example.com/", "https://boardie.example.com.example.net/", "https://boardie.example.com@example.net/", "https://me@boardie.example.com/", "http://boardie.example.com:8080/", "ftp://boardie.example.com/", "//example.net/x", "https:///x" }) |s| try std.testing.expect(follow(http, s) == null);
    for ([_]S{ "https://boardie.example.com:443/x", "/x" }) |s| try std.testing.expect(follow(https, s) != null);
    for ([_]S{ "http://boardie.example.com/x", "http://boardie.example.com:443/x", "https://boardie.example.com:8443/x" }) |s| try std.testing.expect(follow(https, s) == null);
    try std.testing.expectEqualStrings("https://boardie.example.com:8443", origin(follow(http, "https://boardie.example.com:8443/x").?));
}
test "what goes without a proxy" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    c.a = arena.allocator();
    for ([_][2]S{ .{ "*", "x.y" }, .{ "a, Example.com", "example.com" }, .{ "example.com", "x.EXAMPLE.com" }, .{ ".example.com", "x.example.com" }, .{ "*.example.com", "x.example.com" }, .{ "example.com:443", "example.com" }, .{ "10.0.0.0/8", "10.200.0.1" }, .{ "192.168.1.128/25", "192.168.1.200" }, .{ "10.0.0.1", "10.0.0.1" }, .{ "10.0.0.1:443", "10.0.0.1" }, .{ "fd00::/8", "fd12::1" }, .{ "[fd12::1]:443", "fd12::1" }, .{ "0.0.0.0/0", "1.2.3.4" } }) |x| {
        try std.testing.expect(without(x[0], x[1], 443));
    }
    for ([_][2]S{ .{ "", "x.y" }, .{ ",,", "x.y" }, .{ ".example.com", "example.com" }, .{ "example.com", "notexample.com" }, .{ "example.com:80", "example.com" }, .{ "10.0.0.0/8", "11.0.0.1" }, .{ "192.168.1.128/25", "192.168.1.100" }, .{ "10.0.0.0/8", "10.example.com" }, .{ "10.0.0.1", "10.0.0.2" }, .{ "fd00::/8", "10.0.0.1" }, .{ "10.0.0.0/x", "10.0.0.1" } }) |x| {
        try std.testing.expect(!without(x[0], x[1], 443));
    }
    for ([_]S{ "localhost", "127.0.0.1", "127.9.9.9", "::1" }) |x| try std.testing.expect(local(x));
    for ([_]S{ "128.0.0.1", "localhost.example.com", "::2", "10.0.0.1" }) |x| try std.testing.expect(!local(x));
}
