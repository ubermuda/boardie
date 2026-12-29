//! Checks the ID token that a provider gives about somebody who signs in.
const std = @import("std");
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const rsa = std.crypto.Certificate.rsa;
const sha2 = std.crypto.hash.sha2;
const ecdsa = std.crypto.sign.ecdsa;
const base64 = std.base64.url_safe_no_pad.Decoder;

fn parse(comptime T: type, a: Allocator, text: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

const Key = struct { kty: []const u8, kid: []const u8 = "", use: []const u8 = "sig", alg: []const u8 = "", crv: []const u8 = "", n: []const u8 = "", e: []const u8 = "", x: []const u8 = "", y: []const u8 = "" };
pub const Claims = struct { iss: []const u8, sub: []const u8, aud: std.json.Value, exp: f64, nbf: f64 = 0, nonce: []const u8 = "", azp: []const u8 = "" };
pub const Want = struct { issuer: []const u8, audience: []const u8, nonce: []const u8, now: i64 };
/// Never "none", or one with a shared secret.
const Algorithm = enum { RS256, RS384, RS512, PS256, ES256, ES384 };
/// How much two clocks may differ, in seconds.
const slack = 60;

fn decoded(a: Allocator, s: []const u8) ![]const u8 {
    const out = try a.alloc(u8, try base64.calcSizeForSlice(s));
    try base64.decode(out, s);
    return out;
}

/// What the token says, once it is sure that the provider said it, to us, and now.
pub fn verify(a: Allocator, token: []const u8, keys: []const std.json.Value, want: Want) !Claims {
    const last = std.mem.findScalarLast(u8, token, '.') orelse return error.NotAToken;
    const first = std.mem.findScalar(u8, token, '.').?;
    if (first >= last or std.mem.findScalar(u8, token[first + 1 .. last], '.') != null) return error.NotAToken;
    const head = try parse(struct { alg: []const u8, kid: []const u8 = "", crit: ?std.json.Value = null }, a, try decoded(a, token[0..first]));
    if (head.crit != null) return error.UnknownDemand;
    const algorithm = std.meta.stringToEnum(Algorithm, head.alg) orelse return error.UnknownAlgorithm;
    const signature = try decoded(a, token[last + 1 ..]);
    for (keys) |raw| {
        // A key of another kind is not a reason to give up.
        const key = std.json.parseFromValueLeaky(Key, a, raw, .{ .ignore_unknown_fields = true }) catch continue;
        if (head.kid.len > 0 and key.kid.len > 0 and !eql(u8, key.kid, head.kid)) continue;
        if (!eql(u8, key.use, "sig") or (key.alg.len > 0 and !eql(u8, key.alg, head.alg))) continue;
        signed(a, algorithm, key, token[0..last], signature) catch continue;
        break;
    } else return error.WrongSignature;

    const claims = try parse(Claims, a, try decoded(a, token[first + 1 .. last]));
    if (!eql(u8, claims.iss, want.issuer)) return error.WrongIssuer;
    const audiences: []const std.json.Value = switch (claims.aud) {
        .array => |x| x.items,
        else => &.{claims.aud},
    };
    for (audiences) |x| {
        if (x == .string and eql(u8, x.string, want.audience)) break;
    } else return error.WrongAudience;
    const now: f64 = @floatFromInt(want.now);
    if (!(claims.exp > now) or claims.nbf > now + slack) return error.TooLate;
    if (claims.sub.len == 0 or !eql(u8, claims.nonce, want.nonce)) return error.WrongNonce;
    return claims;
}

fn signed(a: Allocator, algorithm: Algorithm, key: Key, message: []const u8, signature: []const u8) !void {
    switch (algorithm) {
        .RS256 => try withRsa(a, key, message, signature, rsa.PKCS1v1_5Signature, sha2.Sha256),
        .RS384 => try withRsa(a, key, message, signature, rsa.PKCS1v1_5Signature, sha2.Sha384),
        .RS512 => try withRsa(a, key, message, signature, rsa.PKCS1v1_5Signature, sha2.Sha512),
        .PS256 => try withRsa(a, key, message, signature, rsa.PSSSignature, sha2.Sha256),
        .ES256 => try withCurve(a, key, message, signature, ecdsa.EcdsaP256Sha256, "P-256"),
        .ES384 => try withCurve(a, key, message, signature, ecdsa.EcdsaP384Sha384, "P-384"),
    }
}

fn withRsa(a: Allocator, key: Key, message: []const u8, signature: []const u8, comptime Signature: type, comptime Hash: type) !void {
    if (!eql(u8, key.kty, "RSA")) return error.WrongKey;
    const n = std.mem.trimStart(u8, try decoded(a, key.n), &.{0});
    // The standard library stops the program at one bit more than whole bytes. No real key has that size.
    if (n.len > 0 and n[0] == 1) return error.WrongKey;
    const public: rsa.PublicKey = try .fromBytes(try decoded(a, key.e), n);
    switch (n.len) {
        inline 256, 384, 512 => |size| {
            if (signature.len != size) return error.WrongSignature;
            try Signature.verify(size, signature[0..size], message, public, Hash);
        },
        else => return error.WrongKey,
    }
}

fn withCurve(a: Allocator, key: Key, message: []const u8, signature: []const u8, comptime Curve: type, comptime name: []const u8) !void {
    const size = Curve.Signature.encoded_length;
    if (!eql(u8, key.kty, "EC") or !eql(u8, key.crv, name)) return error.WrongKey;
    const point = try std.mem.concat(a, u8, &.{ &.{4}, try decoded(a, key.x), try decoded(a, key.y) });
    if (signature.len != size or point.len != size + 1) return error.WrongSignature;
    try Curve.Signature.fromBytes(signature[0..size].*).verify(message, try .fromSec1(point));
}
