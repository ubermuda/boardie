//! Addresses that agents and programs give, and whether a browser may be sent there.
const std = @import("std");
const eql = std.mem.eql;
const startsWith = std.mem.startsWith;
const network = @import("address").network;

/// Schemes that do something in the browser itself, or open files.
const unsafe_schemes = [_][]const u8{ "javascript", "data", "vbscript", "blob", "file", "filesystem", "about", "view-source", "ws", "wss", "ftp", "chrome", "intent" };

pub const Url = struct {
    text: []const u8,
    uri: std.Uri,
    host: []const u8,

    /// An address in plain characters only. Browsers read some others in their own way.
    pub fn parse(text: []const u8) ?Url {
        for (text) |c| if (c <= ' ' or c >= 0x7f or c == '\\' or c == '#') return null;
        const uri = std.Uri.parse(text) catch return null;
        const host = if (uri.host) |h| switch (h) {
            inline else => |s| s,
        } else "";
        if (std.mem.findScalar(u8, host, '%') != null) return null;
        return .{ .text = text, .uri = uri, .host = if (startsWith(u8, host, "[")) network.withoutPort(host) else host };
    }

    pub fn is(u: Url, scheme: []const u8) bool {
        return std.ascii.eqlIgnoreCase(u.uri.scheme, scheme);
    }

    pub fn loopback(u: Url) bool {
        if (std.ascii.eqlIgnoreCase(u.host, "localhost")) return true;
        const a = network.Address.parse(u.host) orelse return false;
        return a.loopback();
    }

    /// Whether a browser may be sent there with a code.
    pub fn safe(u: Url) bool {
        if (u.is("https")) return u.host.len > 0 and u.uri.user == null and u.uri.password == null;
        if (u.is("http")) return u.loopback() and u.uri.user == null and u.uri.password == null;
        for (unsafe_schemes) |s| if (u.is(s)) return false;
        // Windows opens its own programs with ms- and search-ms, and passes them what comes after.
        if (std.ascii.startsWithIgnoreCase(u.uri.scheme, "ms-") or std.ascii.startsWithIgnoreCase(u.uri.scheme, "search")) return false;
        return u.uri.scheme.len > 0 and startsWith(u8, u.text[u.uri.scheme.len..], ":/");
    }

    pub fn part(c: ?std.Uri.Component) []const u8 {
        return switch (c orelse return "") {
            inline else => |s| s,
        };
    }

    /// Whether this is an address that was registered. A program on the person's own computer
    /// listens on any port.
    pub fn fits(u: Url, registered: []const u8) bool {
        if (eql(u8, u.text, registered)) return true;
        const x = parse(registered) orelse return false;
        return u.is("http") and x.is("http") and u.loopback() and u.uri.user == null and u.uri.password == null and std.ascii.eqlIgnoreCase(u.host, x.host) and
            eql(u8, part(u.uri.path), part(x.uri.path)) and eql(u8, part(u.uri.query), part(x.uri.query));
    }
};

test "where a browser may go" {
    const t = std.testing;
    for ([_][]const u8{ "https://agent.example/callback", "http://localhost/callback", "http://127.0.0.1:90/x", "http://[::1]:90/x", "cursor://anysphere.cursor-mcp/oauth/callback", "com.example.app:/done" }) |s| try t.expect(Url.parse(s).?.safe());
    for ([_][]const u8{ "javascript://x/%0aalert(1)", "JavaScript:/x", "data:text/html,x", "http://evil.example/callback", "file:///etc/passwd", "https://", "https://a@evil.example/", "mailto:x", "http://localhost@evil.example/", "http://127.0.0.1.evil.example/" }) |s| {
        if (Url.parse(s)) |u| try t.expect(!u.safe());
    }
    for ([_][]const u8{ "/callback", "https://good.example\\@evil.example/", "https://a.example/\n", "https://a.example/#x" }) |s| try t.expectEqual(null, Url.parse(s));
    try t.expect(Url.parse("http://localhost:4567/callback").?.fits("http://localhost/callback"));
    try t.expect(!Url.parse("http://localhost:4567/other").?.fits("http://localhost/callback"));
    try t.expect(!Url.parse("http://127.0.0.1:4567/callback").?.fits("http://localhost/callback"));
    try t.expect(!Url.parse("https://agent.example:8443/callback").?.fits("https://agent.example/callback"));
}
