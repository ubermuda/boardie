//! The server's settings, from the environment. The names are those of the Go server.
const std = @import("std");
const Allocator = std.mem.Allocator;
const network = @import("network.zig");

pub const Config = struct {
    /// The address people open, without a slash at the end.
    url: []const u8,
    https: bool,
    /// The host in that address, with its port and without.
    host: []const u8,
    hostname: []const u8,
    database: []const u8,
    listen: []const u8,
    proxies: []const network.Range,
    only_local: bool,
    max_upload_mb: u32,
    requests: u32,
    oidc: ?Oidc,

    pub const Oidc = struct { issuer: []const u8, id: []const u8, secret: []const u8, name: []const u8 };

    pub const Error = error{ WrongSetting, OutOfMemory };

    pub fn load(a: Allocator, env: *const std.process.Environ.Map) Error!Config {
        const url = std.mem.trimEnd(u8, try required(env, "BOARDIE_URL"), "/");
        const wrong_url = "BOARDIE_URL must be a full address such as https://boardie.example.com";
        const uri = std.Uri.parse(url) catch return wrong(wrong_url, .{});
        const https = std.mem.eql(u8, uri.scheme, "https");
        if (!https and !std.mem.eql(u8, uri.scheme, "http")) return wrong(wrong_url, .{});
        const host = url[(std.mem.find(u8, url, "://") orelse return wrong(wrong_url, .{})) + 3 ..];
        if (host.len == 0) return wrong(wrong_url, .{});
        if (std.mem.findAny(u8, host, "/?#@") != null) return wrong("BOARDIE_URL can’t have a path: the app needs its own host name", .{});

        var ranges: std.ArrayList(network.Range) = .empty;
        var it = std.mem.splitScalar(u8, env.get("BOARDIE_TRUSTED_PROXIES") orelse "", ',');
        while (it.next()) |x| {
            const s = std.mem.trim(u8, x, " \t");
            if (s.len == 0) continue;
            try ranges.append(a, network.Range.parse(s) orelse return wrong("BOARDIE_TRUSTED_PROXIES: \"{s}\" is not an IP address or range", .{s}));
        }

        const issuer = env.get("BOARDIE_OIDC_ISSUER") orelse "";
        const id = env.get("BOARDIE_OIDC_CLIENT_ID") orelse "";
        if (issuer.len > 0 and id.len == 0) return wrong("BOARDIE_OIDC_CLIENT_ID is needed for OpenID Connect", .{});
        return .{
            .url = url,
            .https = https,
            .host = host,
            .hostname = network.withoutPort(host),
            .database = try required(env, "BOARDIE_DATABASE_URL"),
            .listen = env.get("BOARDIE_LISTEN") orelse ":8080",
            .proxies = ranges.items,
            .only_local = std.mem.eql(u8, env.get("BOARDIE_ONLY_LOCAL") orelse "", "true"),
            .max_upload_mb = try number(env, "BOARDIE_MAX_UPLOAD_MB", 25),
            .requests = try number(env, "BOARDIE_REQUESTS_PER_MINUTE", 600),
            .oidc = if (issuer.len == 0) null else .{
                .issuer = issuer,
                .id = id,
                .secret = env.get("BOARDIE_OIDC_CLIENT_SECRET") orelse "",
                .name = env.get("BOARDIE_OIDC_NAME") orelse "OpenID Connect",
            },
        };
    }

    fn wrong(comptime format: []const u8, args: anytype) Error {
        std.log.err(format, args);
        return error.WrongSetting;
    }

    fn required(env: *const std.process.Environ.Map, comptime name: []const u8) Error![]const u8 {
        const v = env.get(name) orelse "";
        return if (v.len > 0) v else wrong(name ++ " is required", .{});
    }

    fn number(env: *const std.process.Environ.Map, comptime name: []const u8, default: u32) Error!u32 {
        const n = std.fmt.parseInt(u32, env.get(name) orelse return default, 10) catch 0;
        return if (n > 0) n else wrong(name ++ " must be a number of at least 1", .{});
    }
};
