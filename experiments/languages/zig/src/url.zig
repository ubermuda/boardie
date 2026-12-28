//! Addresses as Go's library reads and writes them, so that both servers save the same link, and follow the
//! same redirects.
const std = @import("std");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const Address = @import("network.zig").Address;

pub const Error = error{ BadAddress, OutOfMemory };

/// Which part of an address a text is in. Each has its own characters that have to be written as %XX.
const Part = enum { path, host, zone, fragment };

pub const Url = struct {
    scheme: []const u8 = "",
    /// What comes after the scheme when that isn't a slash, such as in mailto:sam@example.com.
    @"opaque": []const u8 = "",
    /// Whether it has a username or password. Nothing here uses those.
    user: bool = false,
    host: []const u8 = "",
    path: []const u8 = "",
    /// How the path was written, when that isn't the usual way.
    raw_path: []const u8 = "",
    omit_host: bool = false,
    force_query: bool = false,
    query: []const u8 = "",
    fragment: []const u8 = "",
    raw_fragment: []const u8 = "",

    pub fn parse(a: Allocator, given: []const u8) Error!Url {
        const all, const fragment = cut(given, '#');
        for (all) |c| if (c < ' ' or c == 0x7f) return error.BadAddress;
        var u: Url = .{};
        if (eql(u8, all, "*")) u.path = "*" else {
            const scheme, var rest = try schemeOf(all);
            u.scheme = try std.ascii.allocLowerString(a, scheme);
            if (std.mem.endsWith(u8, rest, "?") and std.mem.count(u8, rest, "?") == 1) {
                u.force_query = true;
                rest = rest[0 .. rest.len - 1];
            } else rest, u.query = cut(rest, '?');
            if (!std.mem.startsWith(u8, rest, "/")) {
                if (scheme.len > 0) {
                    u.@"opaque" = rest;
                    try u.setFragment(a, fragment);
                    return u;
                }
                if (std.mem.findScalar(u8, cut(rest, '/')[0], ':') != null) return error.BadAddress;
            }
            if (std.mem.startsWith(u8, rest, "//") and (scheme.len > 0 or !std.mem.startsWith(u8, rest, "///"))) {
                const slash = std.mem.findScalarPos(u8, rest, 2, '/') orelse rest.len;
                try u.setAuthority(a, rest[2..slash]);
                rest = rest[slash..];
            } else if (scheme.len > 0) u.omit_host = true;
            try u.setPath(a, rest);
        }
        try u.setFragment(a, fragment);
        return u;
    }

    fn setAuthority(u: *Url, a: Allocator, s: []const u8) Error!void {
        const sign = std.mem.findScalarLast(u8, s, '@');
        u.host = try hostOf(a, u.scheme, if (sign) |i| s[i + 1 ..] else s);
        const user = s[0 .. sign orelse return];
        for (user) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "-._:~!$&'()*+,;=%@", c) == null) return error.BadAddress;
        _ = try unescape(a, user, .path);
        u.user = true;
    }

    fn setPath(u: *Url, a: Allocator, s: []const u8) Error!void {
        u.path = try unescape(a, s, .path);
        u.raw_path = if (eql(u8, s, try escape(a, u.path, .path))) "" else s;
    }

    fn setFragment(u: *Url, a: Allocator, s: []const u8) Error!void {
        u.fragment = try unescape(a, s, .fragment);
        u.raw_fragment = if (eql(u8, s, try escape(a, u.fragment, .fragment))) "" else s;
    }

    pub fn escapedPath(u: Url, a: Allocator) Allocator.Error![]const u8 {
        if (u.raw_path.len > 0 and valid(u.raw_path, .path)) return u.raw_path;
        return if (eql(u8, u.path, "*")) "*" else escape(a, u.path, .path);
    }

    pub fn text(u: Url, a: Allocator) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        if (u.scheme.len > 0) try out.print(a, "{s}:", .{u.scheme});
        if (u.@"opaque".len > 0) try out.appendSlice(a, u.@"opaque") else {
            // Never for those with a username or password, because nothing saves or asks them.
            std.debug.assert(!u.user);
            if ((u.scheme.len > 0 or u.host.len > 0) and !(u.omit_host and u.host.len == 0)) {
                if (u.host.len > 0 or u.path.len > 0) try out.appendSlice(a, "//");
                try out.appendSlice(a, try escape(a, u.host, .host));
            }
            var path = try u.escapedPath(a);
            if (u.omit_host and u.host.len == 0 and std.mem.startsWith(u8, path, "//")) {
                try out.appendSlice(a, "%2F");
                path = path[1..];
            }
            if (path.len > 0 and path[0] != '/' and u.host.len > 0) try out.append(a, '/');
            if (out.items.len == 0 and std.mem.findScalar(u8, cut(path, '/')[0], ':') != null) try out.appendSlice(a, "./");
            try out.appendSlice(a, path);
        }
        if (u.force_query or u.query.len > 0) try out.print(a, "?{s}", .{u.query});
        if (u.fragment.len > 0) try out.print(a, "#{s}", .{if (u.raw_fragment.len > 0 and valid(u.raw_fragment, .fragment)) u.raw_fragment else try escape(a, u.fragment, .fragment)});
        return out.items;
    }

    /// The host and the port. An address of IPv6 comes without its brackets.
    pub fn at(u: Url) struct { []const u8, []const u8 } {
        var host, var port: []const u8 = .{ u.host, "" };
        if (std.mem.findScalarLast(u8, host, ':')) |i| if (isPort(host[i..])) {
            port = host[i + 1 ..];
            host = host[0..i];
        };
        if (std.mem.startsWith(u8, host, "[") and std.mem.endsWith(u8, host, "]")) host = host[1 .. host.len - 1];
        return .{ host, port };
    }

    /// Where a link on the page at this address leads.
    pub fn resolve(u: Url, a: Allocator, given: []const u8) Error!Url {
        const to: Url = try .parse(a, given);
        var out = to;
        if (to.scheme.len == 0) out.scheme = u.scheme;
        if (to.scheme.len > 0 or to.host.len > 0 or to.user) {
            try out.setPath(a, try steps(a, try to.escapedPath(a), ""));
            return out;
        }
        if (to.path.len == 0 and !to.force_query and to.query.len == 0) {
            out.query = u.query;
            if (to.fragment.len == 0) out.fragment, out.raw_fragment = .{ u.fragment, u.raw_fragment };
        }
        if (to.path.len == 0 and u.@"opaque".len > 0) {
            out.@"opaque" = u.@"opaque";
            return out;
        }
        out.host, out.user = .{ u.host, u.user };
        try out.setPath(a, try steps(a, try u.escapedPath(a), try to.escapedPath(a)));
        return out;
    }
};

fn cut(s: []const u8, c: u8) struct { []const u8, []const u8 } {
    const i = std.mem.findScalar(u8, s, c) orelse return .{ s, "" };
    return .{ s[0..i], s[i + 1 ..] };
}

fn schemeOf(s: []const u8) error{BadAddress}!struct { []const u8, []const u8 } {
    for (s, 0..) |c, i| switch (c) {
        'a'...'z', 'A'...'Z' => {},
        '0'...'9', '+', '-', '.' => if (i == 0) return .{ "", s },
        ':' => return if (i == 0) error.BadAddress else .{ s[0..i], s[i + 1 ..] },
        else => return .{ "", s },
    };
    return .{ "", s };
}

/// Whether it is a colon with nothing but digits after it, or nothing at all.
fn isPort(s: []const u8) bool {
    if (s.len == 0) return true;
    if (s[0] != ':') return false;
    for (s[1..]) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

fn hostOf(a: Allocator, scheme: []const u8, s: []const u8) Error![]const u8 {
    if (std.mem.findScalarLast(u8, s, '[')) |open| {
        if (open > 0) return error.BadAddress;
        const close = std.mem.findScalarLast(u8, s, ']') orelse return error.BadAddress;
        if (!isPort(s[close + 1 ..])) return error.BadAddress;
        const inside = s[1..close];
        const zone = std.mem.find(u8, inside, "%25") orelse inside.len;
        const name = try std.mem.concat(a, u8, &.{ try unescape(a, inside[0..zone], .host), try unescape(a, inside[zone..], .zone) });
        if (six(name) == null) return error.BadAddress;
        return std.mem.concat(a, u8, &.{ "[", name, "]", s[close + 1 ..] });
    }
    if (std.mem.findScalar(u8, s, ':')) |first| {
        const web = eql(u8, scheme, "http") or eql(u8, scheme, "https");
        if (!isPort(s[if (web) first else std.mem.findScalarLast(u8, s, ':').?..])) return error.BadAddress;
    }
    return unescape(a, s, .host);
}

/// An address of IPv6, which can have a zone.
pub fn six(given: []const u8) ?Address {
    const percent = std.mem.findScalar(u8, given, '%');
    if (percent) |i| if (i + 1 == given.len) return null;
    var s = given[0 .. percent orelse given.len];
    var out: [16]u8 = @splat(0);
    var i: usize = 0;
    var gap: ?usize = null;
    if (std.mem.startsWith(u8, s, "::")) {
        gap = 0;
        s = s[2..];
        if (s.len == 0) return .{ .b = out };
    }
    while (i < 16) {
        var n: usize = 0;
        while (n < s.len and std.ascii.isHex(s[n])) n += 1;
        if (n == 0) return null;
        if (n < s.len and s[n] == '.') {
            if (gap == null and i != 12 or i + 4 > 16) return null;
            out[i..][0..4].* = four(s) orelse return null;
            s = "";
            i += 4;
            break;
        }
        if (n > 4) return null;
        std.mem.writeInt(u16, out[i..][0..2], std.fmt.parseInt(u16, s[0..n], 16) catch return null, .big);
        i += 2;
        s = s[n..];
        if (s.len == 0) break;
        if (s[0] != ':' or s.len == 1) return null;
        s = s[1..];
        if (s[0] == ':') {
            if (gap != null) return null;
            gap = i;
            s = s[1..];
            if (s.len == 0) break;
        }
    }
    if (s.len > 0) return null;
    if (i < 16) {
        const g = gap orelse return null;
        std.mem.copyBackwards(u8, out[16 - (i - g) ..], out[g..i]);
        @memset(out[g .. 16 - (i - g)], 0);
    } else if (gap != null) return null;
    return .{ .b = out };
}

pub fn four(s: []const u8) ?[4]u8 {
    var out: [4]u8 = undefined;
    var parts = std.mem.splitScalar(u8, s, '.');
    for (&out) |*o| {
        const p = parts.next() orelse return null;
        if (p.len == 0 or p.len > 3 or p.len > 1 and p[0] == '0') return null;
        for (p) |c| if (!std.ascii.isDigit(c)) return null;
        o.* = std.fmt.parseInt(u8, p, 10) catch return null;
    }
    return if (parts.next() == null) out else null;
}

/// A path without its dots, from where another one is.
fn steps(a: Allocator, base: []const u8, to: []const u8) Allocator.Error![]const u8 {
    const full = if (to.len == 0) base else if (to[0] == '/') to else try std.mem.concat(a, u8, &.{ base[0 .. if (std.mem.findScalarLast(u8, base, '/')) |i| i + 1 else 0], to });
    if (full.len == 0) return "";
    var out: std.ArrayList(u8) = try .initCapacity(a, full.len + 2);
    out.appendAssumeCapacity('/');
    var parts = std.mem.splitScalar(u8, full, '/');
    var first = true;
    var last: []const u8 = "";
    while (parts.next()) |p| {
        last = p;
        if (eql(u8, p, ".")) {
            first = false;
        } else if (eql(u8, p, "..")) {
            out.items.len = if (std.mem.findScalarLast(u8, out.items[1..], '/')) |i| i + 1 else 1;
            first = out.items.len == 1;
        } else {
            if (!first) out.appendAssumeCapacity('/');
            out.appendSliceAssumeCapacity(p);
            first = false;
        }
    }
    if (eql(u8, last, ".") or eql(u8, last, "..")) out.appendAssumeCapacity('/');
    return if (out.items.len > 1 and out.items[1] == '/') out.items[1..] else out.items;
}

fn escaped(c: u8, part: Part) bool {
    if (std.ascii.isAlphanumeric(c)) return false;
    const plain = switch (part) {
        .host, .zone => "!$&'()*+,;=:[]<>\"-_.~",
        .path => "-_.~$&+,/:;=@",
        .fragment => "-_.~$&+,/:;=?@!()*",
    };
    return std.mem.findScalar(u8, plain, c) == null;
}

fn escape(a: Allocator, s: []const u8, part: Part) Allocator.Error![]const u8 {
    for (s) |c| {
        if (escaped(c, part)) break;
    } else return s;
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| if (escaped(c, part)) try out.print(a, "%{X:0>2}", .{c}) else try out.append(a, c);
    return out.items;
}

fn unescape(a: Allocator, s: []const u8, part: Part) Error![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (c != '%') {
            if ((part == .host or part == .zone) and c < 0x80 and escaped(c, part)) return error.BadAddress;
            out.appendAssumeCapacity(c);
            continue;
        }
        if (i + 2 >= s.len) return error.BadAddress;
        const v = std.fmt.charToDigit(s[i + 1], 16) catch return error.BadAddress;
        const byte = v << 4 | (std.fmt.charToDigit(s[i + 2], 16) catch return error.BadAddress);
        if (part == .host and v < 8 and byte != '%') return error.BadAddress;
        if (part == .zone and byte != '%' and byte != ' ' and escaped(byte, .host)) return error.BadAddress;
        out.appendAssumeCapacity(byte);
        i += 2;
    }
    return out.items;
}

/// Whether what was written can stay as it is.
fn valid(s: []const u8, part: Part) bool {
    for (s) |c| if (std.mem.findScalar(u8, "!$&'()*+,;=:@[]%", c) == null and escaped(c, part)) return false;
    return true;
}

test Url {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // What Go's library makes of them. url_test.txt was written by it.
    var lines = std.mem.splitScalar(u8, @embedFile("url_test.txt"), '\n');
    var n: usize = 0;
    while (lines.next()) |line| if (line.len > 0) {
        n += 1;
        const in = try std.json.parseFromSliceLeaky(struct { base: []const u8 = "", in: []const u8, out: ?[]const u8 = null, host: []const u8 = "", port: []const u8 = "", user: bool = false }, a, line, .{});
        const base: ?Url = if (in.base.len > 0) try .parse(a, in.base) else null;
        errdefer std.debug.print("{s}\n", .{line});
        const u = (if (base) |b| b.resolve(a, in.in) else Url.parse(a, in.in)) catch |e| {
            if (e == error.OutOfMemory or in.out != null) return e;
            continue;
        };
        try t.expect(in.out != null);
        try t.expectEqual(in.user, u.user);
        const host, const port = u.at();
        try t.expectEqualStrings(in.host, host);
        try t.expectEqualStrings(in.port, port);
        if (!u.user) try t.expectEqualStrings(in.out.?, try u.text(a));
    };
    try t.expect(n > 100);
}
