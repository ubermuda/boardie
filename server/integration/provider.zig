//! Local HTTP fixtures. Every exchange goes over a real loopback connection.
const std = @import("std");
const h = @import("h.zig");
const c = h.c;
const S = h.S;
const fmt = h.fmt;

fn b64(data: S) S {
    const enc = std.base64.url_safe_no_pad.Encoder;
    return enc.encode(h.a.alloc(u8, enc.calcSize(data.len)) catch unreachable, data);
}

pub fn param(query: S, name: S) S {
    var parts = std.mem.tokenizeAny(u8, query, "?&");
    while (parts.next()) |part| {
        const i = std.mem.findScalar(u8, part, '=') orelse continue;
        if (h.eq(part[0..i], name)) return part[i + 1 ..];
    }
    return "";
}

pub const Reply = struct { body: S, status: usize = 200, mime: S = "application/json", extra: S = "" };
pub const Mock = struct {
    fd: c_int,
    url: S,
    worker: ?std.Thread = null,

    pub fn start(ctx: anytype, comptime reply: fn (@TypeOf(ctx), S, S, S) anyerror!Reply) !*Mock {
        const self = try h.a.create(Mock);
        const fd = c.socket(c.AF_INET, c.SOCK_STREAM | c.SOCK_CLOEXEC, 0);
        if (fd < 0) return error.Socket;
        errdefer _ = c.close(fd);
        var addr = std.mem.zeroes(c.struct_sockaddr_in);
        addr.sin_family = c.AF_INET;
        addr.sin_addr.s_addr = c.htonl(0x7f000001);
        var len: c.socklen_t = @sizeOf(c.struct_sockaddr_in);
        if (c.bind(fd, @ptrCast(&addr), len) != 0 or c.listen(fd, 10) != 0 or c.getsockname(fd, @ptrCast(&addr), &len) != 0) return error.Bind;
        self.* = .{ .fd = fd, .url = fmt("http://127.0.0.1:{d}", .{c.ntohs(addr.sin_port)}) };
        const Serve = struct {
            fn serve(mock: *Mock, context: @TypeOf(ctx)) void {
                while (true) {
                    const conn = c.accept(mock.fd, null, null);
                    if (conn < 0) return;
                    defer _ = c.close(conn);
                    var buf: [65536]u8 = undefined;
                    var n: usize = 0;
                    while (n < buf.len) {
                        const got = c.read(conn, buf[n..].ptr, buf.len - n);
                        if (got <= 0) break;
                        n += @intCast(got);
                        const end = std.mem.find(u8, buf[0..n], "\r\n\r\n") orelse continue;
                        const headers = buf[0..end];
                        var lines = std.mem.tokenizeAny(u8, headers, "\r\n");
                        var req = std.mem.tokenizeScalar(u8, lines.next() orelse break, ' ');
                        _ = req.next();
                        const path = req.next() orelse break;
                        var size: usize = 0;
                        while (lines.next()) |line| {
                            if (std.ascii.startsWithIgnoreCase(line, "content-length:")) size = std.fmt.parseInt(usize, std.mem.trim(u8, line[15..], " "), 10) catch 0;
                        }
                        if (n < end + 4 + size) continue;
                        const out = reply(context, path, headers, buf[end + 4 .. n]) catch |err| blk: {
                            std.debug.print("mock {s}: {t}\n", .{ path, err });
                            break :blk Reply{ .status = 500, .body = "" };
                        };
                        var msg = fmt("HTTP/1.1 {d} Reply\r\n{s}Content-Type: {s}\r\nConnection: close\r\nContent-Length: {d}\r\n\r\n{s}", .{ out.status, out.extra, out.mime, out.body.len, out.body });
                        while (msg.len > 0) {
                            const wrote = c.send(conn, msg.ptr, msg.len, c.MSG_NOSIGNAL);
                            if (wrote <= 0) break;
                            msg = msg[@intCast(wrote)..];
                        }
                        break;
                    }
                }
            }
        };
        self.worker = try std.Thread.spawn(.{}, Serve.serve, .{ self, ctx });
        return self;
    }

    pub fn stop(self: *Mock) void {
        const thread = self.worker orelse return;
        _ = c.shutdown(self.fd, 2);
        thread.join();
        _ = c.close(self.fd);
        self.worker = null;
    }
};

fn ssl(args: []const S, input: S) !S {
    const result = try h.run(args, &.{}, input);
    if (result.code != 0) return error.OpenSSL;
    return result.out;
}

pub const Provider = struct {
    mock: *Mock = undefined,
    url: S = "",
    key: S,
    modulus: S,
    subject: S = "sam",
    wrong: S = "",
    challenge: S = "",
    nonce: S = "",
    invite: S = "",
    terms: S = "",
    during: ?*h.Client = null,
    changed: bool = false,

    pub fn start() !*Provider {
        const p = try h.a.create(Provider);
        const key = fmt("{s}/key.pem", .{h.tmp()});
        _ = try ssl(&.{ "openssl", "genrsa", "-out", key, "2048" }, "");
        const raw = try ssl(&.{ "openssl", "rsa", "-in", key, "-noout", "-modulus" }, "");
        var bytes: [256]u8 = undefined;
        p.* = .{ .key = key, .modulus = b64(try std.fmt.hexToBytes(&bytes, std.mem.trim(u8, raw["Modulus=".len..], " \r\n"))) };
        p.mock = try Mock.start(p, reply);
        p.url = p.mock.url;
        return p;
    }

    pub fn stop(p: *Provider) void {
        p.mock.stop();
    }
    pub fn env(p: *Provider) [4]h.Pair {
        return .{ .{ "BOARDIE_OIDC_ISSUER", p.url }, .{ "BOARDIE_OIDC_CLIENT_ID", "boardie" }, .{ "BOARDIE_OIDC_CLIENT_SECRET", "s" }, .{ "BOARDIE_OIDC_NAME", "Home login" } };
    }

    fn reply(p: *Provider, path: S, _: S, body: S) !Reply {
        if (h.eq(path, "/.well-known/openid-configuration")) return .{ .body = h.json(.{ .issuer = p.url, .authorization_endpoint = fmt("{s}/authorize", .{p.url}), .token_endpoint = fmt("{s}/token", .{p.url}), .jwks_uri = fmt("{s}/keys", .{p.url}), .id_token_signing_alg_values_supported = .{"RS256"} }) };
        if (h.eq(path, "/keys")) return .{ .body = h.json(.{ .keys = .{.{ .kty = "RSA", .kid = "k", .alg = "RS256", .use = "sig", .n = p.modulus, .e = "AQAB" }} }) };
        if (!h.eq(path, "/token")) return .{ .status = 404, .body = "" };
        var sum: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(param(body, "code_verifier"), &sum, .{});
        if (!h.eq(param(body, "code"), "the-code") or !h.eq(b64(&sum), p.challenge)) return .{ .status = 400, .body = "no" };
        if (p.during) |linda| {
            _ = try linda.ok("PUT", "/api/v1/password", .{ .email = "linda@example.com", .password = h.password });
            p.changed = true;
        }
        const now = c.time(null);
        const claims = h.json(.{ .iss = if (h.eq(p.wrong, "iss")) "wrong" else p.url, .aud = if (h.eq(p.wrong, "aud")) @as(S, "wrong") else "boardie", .sub = p.subject, .nonce = if (h.eq(p.wrong, "nonce")) "wrong" else p.nonce, .iat = now, .exp = now + 60 });
        const bare = fmt("{s}.{s}", .{ b64(h.json(.{ .alg = "RS256", .kid = "k" })), b64(claims) });
        const sig = try ssl(&.{ "openssl", "dgst", "-sha256", "-sign", p.key }, bare);
        return .{ .body = h.json(.{ .access_token = "x", .token_type = "Bearer", .id_token = fmt("{s}.{s}", .{ bare, b64(sig) }) }) };
    }

    pub fn visit(p: *Provider, cl: *h.Client, link: bool) !S {
        return p.visitThen(cl, link, "");
    }
    pub fn visitThen(p: *Provider, cl: *h.Client, link: bool, next: S) !S {
        return p.back(cl, try p.begin(cl, link, next));
    }
    pub fn begin(p: *Provider, cl: *h.Client, link: bool, next: S) !S {
        const url = h.str(try cl.ok("POST", "/api/v1/oidc/start", .{ .link = link, .next = next, .invite = p.invite, .terms = p.terms }), "url");
        p.nonce = param(url, "nonce");
        p.challenge = param(url, "code_challenge");
        try h.equal(h.escape(fmt("{s}/auth/oidc/callback", .{cl.server.url})), param(url, "redirect_uri"));
        try h.equal("S256", param(url, "code_challenge_method"));
        return param(url, "state");
    }
    pub fn back(_: *Provider, cl: *h.Client, state: S) !S {
        return (try cl.send("GET", fmt("/auth/oidc/callback?code=the-code&state={s}", .{state}), null)).header("Location");
    }
};
