//! The lines before what a request sends along.
const std = @import("std");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const network = @import("address").network;
const text = @import("text");

/// What a request says, copied from the connection.
pub const Headers = struct {
    authorization: []const u8 = "",
    cookie: []const u8 = "",
    @"accept-encoding": []const u8 = "",
    @"last-event-id": []const u8 = "",
    @"sec-fetch-site": []const u8 = "",
    origin: []const u8 = "",
    host: []const u8 = "",
    @"content-type": []const u8 = "",
    accept: []const u8 = "",
    @"x-forwarded-for": []const u8 = "",
    @"x-real-ip": []const u8 = "",
    forwarded: []const u8 = "",
    @"x-forwarded-host": []const u8 = "",
    @"x-forwarded-proto": []const u8 = "",
    @"cf-connecting-ip": []const u8 = "",
    via: []const u8 = "",
    @"boardie-client": []const u8 = "",
    @"user-agent": []const u8 = "",
    range: []const u8 = "",
    @"if-none-match": []const u8 = "",
    @"if-range": []const u8 = "",
    @"mcp-protocol-version": []const u8 = "",
    @"mcp-method": []const u8 = "",
    @"mcp-name": []const u8 = "",

    pub fn read(a: Allocator, head: []const u8) Allocator.Error!Headers {
        const names = @typeInfo(Headers).@"struct".field_names;
        // They are counted first, so that many small ones don't take much more than they are long.
        var sizes: [names.len]usize = @splat(0);
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        _ = lines.first();
        const all = lines;
        while (lines.next()) |line| inline for (names, &sizes) |name, *size| {
            if (of(line, name)) |x| size.* += x.len + 2;
        };
        var lists: [names.len]std.ArrayList(u8) = undefined;
        for (&lists, sizes) |*list, size| list.* = try .initCapacity(a, size);
        lines = all;
        while (lines.next()) |line| inline for (names, &lists) |name, *list| {
            if (of(line, name)) |x| {
                // A header that comes twice is one list.
                if (list.items.len > 0) list.appendSliceAssumeCapacity(if (comptime eql(u8, name, "cookie")) "; " else ",");
                list.appendSliceAssumeCapacity(x);
            }
        };
        var h: Headers = undefined;
        inline for (names, lists) |name, list| @field(h, name) = list.items;
        return h;
    }

    /// What a line says, if it is the header with that name.
    pub fn of(line: []const u8, name: []const u8) ?[]const u8 {
        if (line.len <= name.len or line[name.len] != ':' or !std.ascii.eqlIgnoreCase(line[0..name.len], name)) return null;
        return std.mem.trim(u8, line[name.len + 1 ..], " \t");
    }

    pub fn copy(h: Headers, a: Allocator) Allocator.Error!Headers {
        var out: Headers = undefined;
        inline for (@typeInfo(Headers).@"struct".field_names) |name| @field(out, name) = try a.dupe(u8, @field(h, name));
        return out;
    }

    pub fn cookieNamed(h: Headers, name: []const u8) []const u8 {
        var it = std.mem.splitScalar(u8, h.cookie, ';');
        while (it.next()) |c| {
            const x = std.mem.trim(u8, c, " ");
            if (x.len > name.len and x[name.len] == '=' and std.mem.startsWith(u8, x, name)) return x[name.len + 1 ..];
        }
        return "";
    }

    /// The key or token that came with it.
    pub fn bearer(h: Headers) []const u8 {
        const at = std.mem.findScalar(u8, h.authorization, ' ') orelse return "";
        return if (std.ascii.eqlIgnoreCase(h.authorization[0..at], "bearer")) text.trim(h.authorization[at..]) else "";
    }

    pub fn visit(h: Headers, peer: network.Address) network.Visit {
        const forwarded = h.@"x-forwarded-for".len + h.@"x-real-ip".len + h.forwarded.len + h.@"x-forwarded-host".len +
            h.@"x-forwarded-proto".len + h.@"cf-connecting-ip".len + h.via.len > 0;
        return .{ .peer = peer, .host = h.host, .forwarded_for = h.@"x-forwarded-for", .forwarded = forwarded };
    }

    /// Whether another website made a browser send this. Those can't use its session or its place
    /// on the network.
    pub fn foreign(h: Headers, method: []const u8) bool {
        if (eql(u8, method, "GET") or eql(u8, method, "HEAD") or eql(u8, method, "OPTIONS")) return false;
        const site = h.@"sec-fetch-site";
        if (site.len > 0) return !eql(u8, site, "same-origin") and !eql(u8, site, "none");
        if (h.origin.len == 0) return false;
        const at = std.mem.find(u8, h.origin, "://") orelse return true;
        return !eql(u8, h.origin[at + 3 ..], h.host);
    }
};

/// Whether a request says only once, and clearly, how long it is and which server it is for. Something
/// in front of this server could otherwise see another request in it. Go refuses the same.
pub fn clear(head: []const u8) bool {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    const newer = std.mem.endsWith(u8, lines.first(), " HTTP/1.1");
    var sized: usize = 0;
    var hosts: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        const colon = std.mem.findScalar(u8, line, ':') orelse return false;
        if (colon == 0) return false;
        for (line[0..colon]) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "!#$%&'*+-.^_`|~", c) == null) return false;
        for (line[colon..]) |c| if ((c < ' ' and c != '\t') or c == 0x7f) return false;
        if (Headers.of(line, "content-length")) |n| {
            sized += 1;
            if (n.len == 0) return false;
            for (n) |c| if (!std.ascii.isDigit(c)) return false;
        } else if (Headers.of(line, "transfer-encoding")) |x| {
            sized += 1;
            if (!std.ascii.eqlIgnoreCase(x, "chunked")) return false;
        } else if (Headers.of(line, "host")) |x| {
            hosts += 1;
            for (x) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "!$%&()*+,-.:;=[]'_~", c) == null) return false;
        }
    }
    return sized <= 1 and (hosts == 1 or (hosts == 0 and !newer));
}
