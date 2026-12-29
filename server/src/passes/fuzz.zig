const std = @import("std");
const Smith = std.testing.Smith;
const t = std.testing;
const odd = @import("odd");
const passes = @import("passes.zig");
const Url = passes.Url;
const token = passes.token;

test "fuzz sessions" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            const words = [_][]const u8{ "\xf8", "\xff", "\x80", "\x7f", "\x02", "\x01\x01", "\x06string", "\x05owner", "\x07browser", "\x03int", "\x05round", "\x00\x01" };
            var inner: [150]u8 = undefined;
            var room: [200]u8 = undefined;
            var w: std.Io.Writer = .fixed(&room);
            // A length that is right, before what it is about.
            const x = odd.mix(s, inner[0..120], &words);
            if (s.boolWeighted(1, 3)) w.writeAll(&.{@intCast(x.len)}) catch unreachable;
            w.writeAll(x) catch unreachable;
            const got = passes.gob.session(w.buffered()) catch return;
            try t.expect(got.person.len + got.browser.len <= w.end);
        }
    }.f, .{});
}

test "fuzz descriptions" {
    try t.fuzz({}, struct {
        const names = [_][]const u8{ "redirect_uris", "client_name", "grant_types", "response_types", "post_logout_redirect_uris", "frontchannel_logout_uri", "logo_uri", "jwks", "jwks_uri", "x_alg", "token_endpoint_auth_method", "token_endpoint_auth_methods_supported", "request_uris", "Scope", "default_max_age" };

        fn text(s: *Smith, w: *std.Io.Writer) !void {
            var room: [100]u8 = undefined;
            try w.print("\"{s}\"", .{odd.mix(s, &room, &.{ "https://a.example", "http://", "a.b:/", ".", "-", ":", "/", "[", "]", "?iss=", "&", "#", "%", "none", "authorization_code", "code", "HS256", "\\ud800", "\\n" })});
        }

        fn fields(s: *Smith, w: *std.Io.Writer) !void {
            while (!s.eosWeightedSimple(3, 1)) {
                try w.print(",\"{s}\":", .{names[s.index(names.len)]});
                switch (s.value(enum { text, list, keys, other })) {
                    .text => try text(s, w),
                    .list => {
                        try w.writeByte('[');
                        try text(s, w);
                        if (s.value(bool)) {
                            try w.writeByte(',');
                            try text(s, w);
                        }
                        try w.writeByte(']');
                    },
                    .keys => {
                        try w.writeAll("{\"keys\":[{\"kty\":");
                        try text(s, w);
                        try w.writeAll("}]}");
                    },
                    .other => try w.writeAll(([_][]const u8{ "null", "1e999", "[[", "true", "{}", "[7]", "-0" })[s.index(7)]),
                }
            }
        }

        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            var room: [2000]u8 = undefined;
            var w: std.Io.Writer = .fixed(&room);
            w.writeAll("{\"client_id\":\"https://a.example/c\"") catch unreachable;
            fields(s, &w) catch return;
            w.writeAll("}") catch return;
            _ = passes.description.read(arena.allocator(), "https://a.example/c", w.buffered()) catch |e| return if (e == error.OutOfMemory) e;
        }
    }.f, .{});
}

test "fuzz where a browser may go" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            const words = [_][]const u8{ "https", "http", "javascript", "JAVASCRIPT", "data", "ms-x", "a.b", ":", "/", "//", "://", "@", "[", "]", "::1", "localhost", "127.0.0.1", "a.example", ":99999", ":0", "%", "%2F", "?", "#", "\\", ".", " " };
            var one: [100]u8 = undefined;
            var two: [100]u8 = undefined;
            const x, const y = .{ odd.mix(s, &one, &words), odd.mix(s, &two, &words) };
            const u = Url.parse(x) orelse return;
            _ = Url.part(u.uri.path);
            try t.expect(u.fits(x));
            _ = u.fits(y);
            if (!u.safe()) return;
            for ([_][]const u8{ "javascript:", "data:", "file:" }) |bad| try t.expect(!std.ascii.startsWithIgnoreCase(x, bad));
        }
    }.f, .{});
}

test "fuzz how long to keep" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [100]u8 = undefined;
            const x: passes.Lasts = .read(odd.mix(s, &room, &.{ "max-age", "s-maxage", "no-cache", "no-store", "private", "=", ",", "\"", "0", "4294967295", "4294967296", "-1", " " }));
            try t.expect(x.seconds >= 0 and x.seconds <= 24 * 3600);
        }
    }.f, .{});
}

const Curve = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const encoder = std.base64.url_safe_no_pad.Encoder;

fn encoded(a: std.mem.Allocator, x: []const u8) ![]const u8 {
    return encoder.encode(try a.alloc(u8, encoder.calcSize(x.len)), x);
}

const want: token.Want = .{ .issuer = "https://a.example", .audience = "me", .nonce = "n", .now = 1000 };
const good_claims = "{\"iss\":\"https://a.example\",\"sub\":\"s\",\"aud\":[\"x\",\"me\"],\"exp\":1001,\"nonce\":\"n\"}";

/// A token that a provider signed, and its key.
fn made(a: std.mem.Allocator, head: []const u8, claims: []const u8) !struct { []const u8, []const std.json.Value } {
    const pair: Curve.KeyPair = try .generateDeterministic(@splat(7));
    const message = try std.fmt.allocPrint(a, "{s}.{s}", .{ try encoded(a, head), try encoded(a, claims) });
    const signature = (try pair.sign(message, null)).toBytes();
    const point = pair.public_key.toUncompressedSec1();
    const key = try std.fmt.allocPrint(a, "[{{\"kty\":\"RSA\",\"n\":\"AQ\",\"e\":\"AQ\"}},{{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"{s}\",\"y\":\"{s}\"}}]", .{ try encoded(a, point[1..33]), try encoded(a, point[33..65]) });
    return .{ try std.fmt.allocPrint(a, "{s}.{s}", .{ message, try encoded(a, &signature) }), try std.json.parseFromSliceLeaky([]const std.json.Value, a, key, .{}) };
}

test "a token has to be for us, and for now" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "{\"alg\":\"ES256\"}";
    const good, const keys = try made(a, head, good_claims);
    try t.expectEqualStrings("s", (try token.verify(a, good, keys, want)).sub);
    try t.expectError(error.WrongSignature, token.verify(a, good, &.{}, want));
    for ([_]struct { anyerror, []const u8, []const u8 }{
        .{ error.UnknownAlgorithm, "{\"alg\":\"none\"}", good_claims },
        .{ error.UnknownAlgorithm, "{\"alg\":\"HS256\"}", good_claims },
        .{ error.WrongSignature, "{\"alg\":\"ES384\"}", good_claims },
        .{ error.UnknownDemand, "{\"alg\":\"ES256\",\"crit\":[\"x\"]}", good_claims },
        .{ error.WrongIssuer, head, "{\"iss\":\"https://b.example\",\"sub\":\"s\",\"aud\":\"me\",\"exp\":1001,\"nonce\":\"n\"}" },
        .{ error.WrongAudience, head, "{\"iss\":\"https://a.example\",\"sub\":\"s\",\"aud\":\"you\",\"exp\":1001,\"nonce\":\"n\"}" },
        .{ error.TooLate, head, "{\"iss\":\"https://a.example\",\"sub\":\"s\",\"aud\":\"me\",\"exp\":1000,\"nonce\":\"n\"}" },
        .{ error.WrongNonce, head, "{\"iss\":\"https://a.example\",\"sub\":\"s\",\"aud\":\"me\",\"exp\":1001,\"nonce\":\"m\"}" },
        .{ error.WrongNonce, head, "{\"iss\":\"https://a.example\",\"sub\":\"\",\"aud\":\"me\",\"exp\":1001,\"nonce\":\"n\"}" },
    }) |x| {
        const bad, const its = try made(a, x[1], x[2]);
        try t.expectError(x[0], token.verify(a, bad, its, want));
    }
}

test "a key of an odd size" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var n: [256]u8 = @splat(1);
    const signature: [256]u8 = @splat(0);
    for ([_]u8{ 0, 1, 2, 3, 0x7f, 0x80, 0xff }) |first| for ([_][]const u8{ "RS256", "PS256" }) |algorithm| {
        n[0] = first;
        const keys = try std.fmt.allocPrint(a, "[{{\"kty\":\"RSA\",\"n\":\"{s}\",\"e\":\"AQAB\"}}]", .{try encoded(a, &n)});
        const head = try std.fmt.allocPrint(a, "{{\"alg\":\"{s}\"}}", .{algorithm});
        const all = try std.fmt.allocPrint(a, "{s}.{s}.{s}", .{ try encoded(a, head), try encoded(a, good_claims), try encoded(a, &signature) });
        try t.expectError(error.WrongSignature, token.verify(a, all, try std.json.parseFromSliceLeaky([]const std.json.Value, a, keys, .{}), want));
    };
}

test "fuzz tokens" {
    var kept: std.heap.ArenaAllocator = .init(t.allocator);
    defer kept.deinit();
    const Made = @typeInfo(@typeInfo(@TypeOf(made)).@"fn".return_type.?).error_union.payload;
    const one: Made = try made(kept.allocator(), "{\"alg\":\"ES256\"}", good_claims);
    try t.fuzz(one, struct {
        fn f(x: Made, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            const good, const keys = x;
            const bad = try arena.allocator().dupe(u8, good);
            bad[s.index(bad.len)] = if (s.value(bool)) '.' else s.value(u8);
            // Nothing that was changed gets through.
            if (std.mem.eql(u8, good, bad)) return;
            if (token.verify(arena.allocator(), bad, keys, want)) |_| return error.Accepted else |_| {}
        }
    }.f, .{});
}

test "fuzz keys" {
    try t.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const algorithm = ([_][]const u8{ "RS256", "RS384", "RS512", "PS256", "ES256", "ES384" })[s.index(6)];
            var room: [514]u8 = undefined;
            // Numbers of the usual sizes, with odd ends.
            const n = room[0..([_]usize{ 256, 256, 256, 32, 48, 384, 512, 255, 0, 1, 257, 514 })[s.index(12)]];
            @memset(n, s.value(u8));
            if (n.len > 0) {
                n[0] = if (s.value(bool)) s.valueRangeAtMost(u8, 0, 2) else odd.number(s, u8);
                n[n.len - 1] = odd.number(s, u8);
            }
            var small: [5]u8 = undefined;
            const e = if (s.value(bool)) "\x01\x00\x01" else small[0..s.slice(&small)];
            const curve = s.value(bool);
            const key: std.json.Value = .{ .object = try .init(a, &.{ "kty", "crv", "n", "e", "x", "y" }, &.{
                .{ .string = if (algorithm[0] == 'E') "EC" else "RSA" }, .{ .string = if (curve) "P-256" else "P-384" },
                .{ .string = try encoded(a, n) },                        .{ .string = try encoded(a, e) },
                .{ .string = try encoded(a, n) },                        .{ .string = try encoded(a, n) },
            }) };
            const signature = try a.alloc(u8, if (s.boolWeighted(1, 7)) n.len else ([_]usize{ 0, 64, 96, 256 })[s.index(4)]);
            @memset(signature, s.value(u8));
            if (signature.len > 0 and s.value(bool)) signature[0] = 0;
            const head = try std.fmt.allocPrint(a, "{{\"alg\":\"{s}\"}}", .{algorithm});
            const all = try std.fmt.allocPrint(a, "{s}.{s}.{s}", .{ try encoded(a, head), try encoded(a, good_claims), try encoded(a, signature) });
            // An exponent of one, or a small number to its power, would be a signature that anybody can make.
            _ = token.verify(a, all, &.{key}, want) catch return;
            return error.AnybodyCanSign;
        }
    }.f, .{});
}
