//! What a program says about itself at its web address, in the way of OAuth client ID metadata documents.
//! The same is refused as by the Go server's library. Little of it means anything here, but a program that
//! says one thing and does another is better not trusted.
const std = @import("std");
const eql = std.mem.eql;
const same = std.ascii.eqlIgnoreCase;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Object = std.json.ObjectMap;
const Address = @import("address").network.Address;

pub const Description = struct {
    client_name: []const u8 = "",
    redirect_uris: []const []const u8 = &.{},
};

pub const Error = error{
    /// It says that it belongs to another address.
    AnotherProgram,
    NotUsable,
    OutOfMemory,
};

/// What it can say, by the kind of value.
const texts = [_][]const u8{
    "client_name",                             "token_endpoint_auth_method",           "scope",
    "software_id",                             "software_statement",                   "software_version",
    "application_type",                        "subject_type",                         "frontchannel_logout_uri",
    "id_token_signed_response_alg",            "id_token_encrypted_response_alg",      "id_token_encrypted_response_enc",
    "userinfo_signed_response_alg",            "userinfo_encrypted_response_alg",      "userinfo_encrypted_response_enc",
    "request_object_signing_alg",              "request_object_encryption_alg",        "request_object_encryption_enc",
    "token_endpoint_auth_signing_alg",         "backchannel_token_delivery_mode",      "backchannel_authentication_request_signing_alg",
    "tls_client_auth_subject_dn",              "tls_client_auth_san_dns",              "tls_client_auth_san_uri",
    "tls_client_auth_san_ip",                  "tls_client_auth_san_email",            "id_token_signed_response_kid",
    "id_token_encrypted_response_kid",         "userinfo_signed_response_kid",         "userinfo_encrypted_response_kid",
    "request_object_signing_kid",              "request_object_encryption_kid",        "authorization_signed_response_kid",
    "authorization_signed_response_alg",       "authorization_encrypted_response_kid", "authorization_encrypted_response_alg",
    "authorization_encrypted_response_enc",    "introspection_signed_response_kid",    "introspection_signed_response_alg",
    "introspection_encrypted_response_kid",    "introspection_encrypted_response_alg", "introspection_encrypted_response_enc",
    "access_token_signed_response_kid",        "access_token_signed_response_alg",     "access_token_encrypted_response_kid",
    "access_token_encrypted_response_alg",     "access_token_encrypted_response_enc",  "introspection_endpoint_auth_method",
    "introspection_endpoint_auth_signing_alg", "revocation_endpoint_auth_method",      "revocation_endpoint_auth_signing_alg",
};
const lists = [_][]const u8{
    "redirect_uris",                               "grant_types",                         "response_types",
    "contacts",                                    "default_acr_values",                  "post_logout_redirect_uris",
    "backchannel_endpoint_login_hint_token_types", "token_exchange_subject_token_types",  "token_exchange_actor_token_types",
    "token_exchange_request_token_types",          "token_exchange_permitted_client_ids", "authorization_grant_profiles_supported",
    "response_modes",                              "audience",                            "resource",
    "authorization_details_types",                 "request_uris",
};
const switches = [_][]const u8{
    "require_auth_time",                     "require_signed_request_object",   "backchannel_logout_session_required",
    "frontchannel_logout_session_required",  "backchannel_user_code_parameter", "tls_client_certificate_bound_access_tokens",
    "require_pushed_authorization_requests", "dpop_bound_access_tokens",
};
/// Those of the texts that must be addresses with https.
const addresses = [_][]const u8{
    "client_uri",         "logo_uri",               "tos_uri",                                  "policy_uri", "jwks_uri", "sector_identifier_uri",
    "initiate_login_uri", "backchannel_logout_uri", "backchannel_client_notification_endpoint",
};
const others = [_][]const u8{ "client_id", "client_secret", "client_secret_expires_at", "token_endpoint_auth_methods_supported", "jwks", "default_max_age" };
const known = texts ++ lists ++ switches ++ addresses ++ others;

const with_secret = [_][]const u8{ "client_secret_basic", "client_secret_post", "client_secret_jwt" };
const secret_wraps = [_][]const u8{ "dir", "A128KW", "A192KW", "A256KW", "A128GCMKW", "A192GCMKW", "A256GCMKW" };
const secret_parts = [_][]const u8{ "d", "p", "q", "dp", "dq", "qi", "oth", "k" };

fn among(all: []const []const u8, x: []const u8) bool {
    for (all) |y| if (same(x, y)) return true;
    return false;
}

fn text(o: Object, name: []const u8) Error![]const u8 {
    return switch (o.get(name) orelse return "") {
        .string => |s| s,
        .null => "",
        else => error.NotUsable,
    };
}

fn list(a: Allocator, o: Object, name: []const u8) Error![]const []const u8 {
    const all = switch (o.get(name) orelse return &.{}) {
        .array => |x| x.items,
        .null => return &.{},
        else => return error.NotUsable,
    };
    const out = try a.alloc([]const u8, all.len);
    for (out, all) |*x, v| x.* = switch (v) {
        .string => |s| s,
        .null => "",
        else => return error.NotUsable,
    };
    return out;
}

fn has(all: []const []const u8, x: []const u8) bool {
    for (all) |y| if (eql(u8, x, y)) return true;
    return false;
}

/// Reads the description at `id`. Where a browser may go is for the caller to check.
pub fn read(a: Allocator, id: []const u8, json_text: []const u8) Error!Description {
    const o = switch (std.json.parseFromSliceLeaky(Value, a, json_text, .{ .duplicate_field_behavior = .use_last }) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.NotUsable) {
        .object => |x| x,
        else => return error.NotUsable,
    };
    for (o.keys()) |k| for (known) |name| if (same(k, name) and !eql(u8, k, name)) return error.NotUsable;
    const own = o.get("client_id") orelse return error.AnotherProgram;
    if (own != .string or !eql(u8, own.string, id)) return error.AnotherProgram;

    // Everybody can read this, so nothing in it can be a secret.
    if (o.contains("client_secret") or o.contains("client_secret_expires_at")) return error.NotUsable;
    for (o.keys(), o.values()) |k, v| {
        if (!std.ascii.endsWithIgnoreCase(k, "_alg") or v != .string) continue;
        if (std.ascii.startsWithIgnoreCase(v.string, "HS") or std.ascii.startsWithIgnoreCase(v.string, "PBES2-") or among(&secret_wraps, v.string)) return error.NotUsable;
    }
    for ([_][]const u8{ "token_endpoint_auth_method", "introspection_endpoint_auth_method", "revocation_endpoint_auth_method" }) |name| {
        if (among(&with_secret, try text(o, name))) return error.NotUsable;
    }
    try keys(o);

    // How it says who it is: not at all, because it can't keep a secret.
    const method = try text(o, "token_endpoint_auth_method");
    if (o.get("token_endpoint_auth_methods_supported")) |v| {
        if (v != .array) return error.NotUsable;
        const methods = try list(a, o, "token_endpoint_auth_methods_supported");
        for (methods) |x| if (among(&with_secret, x)) return error.NotUsable;
        if (o.contains("token_endpoint_auth_method") and !has(methods, method)) return error.NotUsable;
        if (!has(methods, "none")) return error.NotUsable;
    } else if (method.len > 0 and !eql(u8, method, "none")) return error.NotUsable;

    for (texts) |name| _ = try text(o, name);
    for (lists) |name| _ = try list(a, o, name);
    for (switches) |name| if (o.get(name)) |v| if (v != .bool and v != .null) return error.NotUsable;
    if (o.get("default_max_age")) |v| if (v != .integer and v != .null) return error.NotUsable;
    for (addresses) |name| if (!secure(try text(o, name))) return error.NotUsable;
    for (try list(a, o, "request_uris")) |x| if (!secure(x)) return error.NotUsable;
    for (try list(a, o, "post_logout_redirect_uris")) |x| if (!afterwards(x)) return error.NotUsable;
    const out: Description = .{ .client_name = try text(o, "client_name"), .redirect_uris = try list(a, o, "redirect_uris") };
    try leaving(try text(o, "frontchannel_logout_uri"), out.redirect_uris);

    // Something of what it wants to do has to be possible here.
    const grants = try list(a, o, "grant_types");
    const profiles = try list(a, o, "authorization_grant_profiles_supported");
    if (has(profiles, "urn:ietf:params:oauth:grant-profile:id-jag") and !(has(grants, "urn:ietf:params:oauth:grant-type:token-exchange") and has(grants, "urn:ietf:params:oauth:grant-type:jwt-bearer"))) return error.NotUsable;
    const with_code = grants.len == 0 or has(grants, "authorization_code");
    if (!with_code and !has(grants, "refresh_token")) return error.NotUsable;
    const answers = try list(a, o, "response_types");
    if (with_code and answers.len > 0 and !has(answers, "code")) return error.NotUsable;
    const modes = try list(a, o, "response_modes");
    if (modes.len > 0 and !has(modes, "query")) return error.NotUsable;
    return out;
}

/// Keys that it signs with. They have to be the public half.
fn keys(o: Object) Error!void {
    const set = switch (o.get("jwks") orelse return) {
        .object => |x| x,
        .null => return,
        else => return error.NotUsable,
    };
    if ((try text(o, "jwks_uri")).len > 0) return error.NotUsable;
    const all = switch (set.get("keys") orelse return error.NotUsable) {
        .array => |x| x.items,
        else => return error.NotUsable,
    };
    for (all) |key| {
        if (key != .object) return error.NotUsable;
        for (key.object.keys(), key.object.values()) |k, v| {
            if (among(&secret_parts, k)) return error.NotUsable;
            if (same(k, "kty") and v == .string and same(v.string, "oct")) return error.NotUsable;
        }
    }
}

const Parts = struct { uri: std.Uri, host: []const u8 };

fn parse(s: []const u8) ?Parts {
    for (s) |c| if (c < ' ' or c == 0x7f) return null;
    const uri = std.Uri.parse(s) catch return null;
    const host = switch (uri.host orelse std.Uri.Component{ .raw = "" }) {
        inline else => |h| h,
    };
    return .{ .uri = uri, .host = std.mem.trim(u8, host, "[]") };
}

/// Whether it is an address with https, or nothing.
fn secure(s: []const u8) bool {
    if (s.len == 0) return true;
    const x = parse(s) orelse return false;
    return same(x.uri.scheme, "https") and x.host.len > 0;
}

/// Whether a browser may go there after somebody signed out.
fn afterwards(s: []const u8) bool {
    const x = parse(s) orelse return false;
    if (std.mem.findScalar(u8, s, '#')) |at| if (at + 1 < s.len) return false;
    if (same(x.uri.scheme, "https")) return x.host.len > 0;
    if (same(x.uri.scheme, "http")) return if (Address.parse(x.host)) |a| a.loopback() else false;
    // A scheme of the program's own, which is a domain backwards.
    if (std.mem.findScalar(u8, x.uri.scheme, '.') == null) return false;
    var labels = std.mem.splitScalar(u8, x.uri.scheme, '.');
    while (labels.next()) |l| {
        if (l.len == 0 or l[0] == '-' or l[l.len - 1] == '-') return false;
        for (l) |c| if (!std.ascii.isAlphanumeric(c) and c != '-') return false;
    }
    return true;
}

/// Where a browser goes to sign out has to be on the same site as one of the others.
fn leaving(s: []const u8, redirects: []const []const u8) Error!void {
    if (s.len == 0) return;
    if (!secure(s) or std.mem.findScalar(u8, s, '#') != null) return error.NotUsable;
    const x = parse(s).?;
    if (x.uri.query) |q| {
        var it = std.mem.splitScalar(u8, switch (q) {
            inline else => |v| v,
        }, '&');
        while (it.next()) |p| {
            const name = p[0 .. std.mem.findScalar(u8, p, '=') orelse p.len];
            if (eql(u8, name, "iss") or eql(u8, name, "sid")) return error.NotUsable;
        }
    }
    for (redirects) |r| {
        const y = parse(r) orelse continue;
        if (same(y.uri.scheme, "https") and same(x.host, y.host) and (x.uri.port orelse 443) == (y.uri.port orelse 443)) return;
    }
    return error.NotUsable;
}

test read {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const id = "https://agent.example/c.json";
    const start = "{\"client_id\":\"" ++ id ++ "\",\"client_name\":\"Agent\",\"redirect_uris\":[\"https://agent.example/cb\"]";
    for ([_][]const u8{
        "",
        ",\"token_endpoint_auth_method\":\"none\",\"grant_types\":[\"authorization_code\",\"refresh_token\"],\"response_types\":[\"code\"]",
        ",\"token_endpoint_auth_methods_supported\":[\"private_key_jwt\",\"none\"]",
        ",\"jwks\":{\"keys\":[{\"kty\":\"EC\",\"crv\":\"P-256\",\"x\":\"a\",\"y\":\"b\"}]},\"logo_uri\":\"https://agent.example/logo.png\"",
        ",\"post_logout_redirect_uris\":[\"com.example.app:/done\",\"http://127.0.0.1/x\"],\"something\":{\"else\":1}",
        ",\"frontchannel_logout_uri\":\"https://agent.example/out?x=1\"",
    }) |more| {
        const d = try read(a, id, try std.mem.concat(a, u8, &.{ start, more, "}" }));
        try t.expectEqualStrings("Agent", d.client_name);
        try t.expectEqual(1, d.redirect_uris.len);
    }
    for ([_][]const u8{
        ",\"client_secret\":\"x\"}",
        ",\"client_secret_expires_at\":0}",
        ",\"Client_Name\":\"Other\"}",
        ",\"token_endpoint_auth_method\":\"client_secret_basic\"}",
        ",\"token_endpoint_auth_method\":\"private_key_jwt\"}",
        ",\"token_endpoint_auth_methods_supported\":[\"private_key_jwt\"]}",
        ",\"token_endpoint_auth_methods_supported\":[\"none\"],\"token_endpoint_auth_method\":\"private_key_jwt\"}",
        ",\"id_token_signed_response_alg\":\"HS256\"}",
        ",\"something_alg\":\"dir\"}",
        ",\"jwks\":{\"keys\":[{\"kty\":\"oct\"}]}}",
        ",\"jwks\":{\"keys\":[{\"kty\":\"EC\",\"d\":\"x\"}]}}",
        ",\"jwks\":{\"keys\":[]},\"jwks_uri\":\"https://agent.example/keys\"}",
        ",\"logo_uri\":\"http://agent.example/logo.png\"}",
        ",\"jwks\":{}}",
        ",\"logo_uri\":7}",
        ",\"scope\":[\"read\"]}",
        ",\"contacts\":\"x\"}",
        ",\"grant_types\":[\"implicit\"]}",
        ",\"response_types\":[\"token\"]}",
        ",\"post_logout_redirect_uris\":[\"http://agent.example/\"]}",
        ",\"frontchannel_logout_uri\":\"https://other.example/out\"}",
        ",\"frontchannel_logout_uri\":\"https://agent.example/out?sid=1\"}",
        "} {}",
        "",
    }) |more| try t.expectError(error.NotUsable, read(a, id, try std.mem.concat(a, u8, &.{ start, more })));
    try t.expectError(error.AnotherProgram, read(a, "https://agent.example/other", start ++ "}"));
    try t.expectError(error.AnotherProgram, read(a, id, "{}"));
    try t.expectError(error.NotUsable, read(a, id, "[]"));
}
