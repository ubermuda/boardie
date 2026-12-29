//! Signing in with an OpenID Connect provider: finding it, and checking what it says.
const std = @import("std");
const eql = std.mem.eql;
const Config = @import("config.zig").Config;
const Fetch = @import("outside").fetch.Fetch;
const main = @import("main.zig");
const passes = @import("passes");
const rules = @import("rules.zig");
const access = @import("access.zig");
const signin = @import("signin.zig");
const R = *rules.Request;
const E = rules.Request.Error;
const Call = main.Call;
const Reply = main.Reply;

pub const callback = "/auth/oidc/callback";

const Provider = struct {
    issuer: []const u8,
    authorization_endpoint: []const u8,
    token_endpoint: []const u8,
    jwks_uri: []const u8,
    /// Basic when it doesn't say.
    token_endpoint_auth_methods_supported: []const []const u8 = &.{"client_secret_basic"},
};

/// Reads JSON, and passes over what isn't known.
fn parse(comptime T: type, r: R, text: []const u8) !T {
    return std.json.parseFromSliceLeaky(T, r.a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}

/// Asks the provider for its addresses, which also shows whether it is there.
fn find(f: *Fetch, r: R, p: Config.Oidc) !Provider {
    const at = try std.mem.concat(r.a, u8, &.{ std.mem.trimEnd(u8, p.issuer, "/"), "/.well-known/openid-configuration" });
    const answer = try f.get(r.a, .{ .url = at });
    if (answer.status != 200) return error.ProviderRefused;
    const found = try parse(Provider, r, answer.body);
    if (!eql(u8, found.issuer, p.issuer)) {
        std.log.warn("BOARDIE_OIDC_ISSUER has to be exactly what the provider calls itself: it is {s}, and the provider says {s}", .{ p.issuer, found.issuer });
        return error.OtherIssuer;
    }
    return found;
}

pub fn escaped(r: R, s: []const u8) E![]const u8 {
    return r.print("{f}", .{std.fmt.alt(std.Uri.Component{ .raw = s }, .formatEscaped)});
}

const Start = struct { link: bool = false, invite: []const u8 = "", name: []const u8 = "", color: []const u8 = "", terms: []const u8 = "", next: []const u8 = "" };

pub fn start(c: *Call) E!Reply {
    const r = c.r;
    try c.app.trips.check(r, try c.attempts(), "Too many attempts. Wait a minute and try again.");
    const in = try c.take(Start);
    const p = c.app.config.oidc orelse return r.fail(404, "OpenID Connect isn’t set up.", .{});
    if (in.next.len > 1000 or in.invite.len > 100 or in.name.len > 1000 or in.color.len > 20 or in.terms.len > 100) return r.unfit(422, "expected length <= 1000");
    if (in.link) try c.app.access.mayLink(r, (try signin.known(c)).person);
    const found = find(&c.app.fetch, r, p) catch |e| switch (e) {
        error.OtherIssuer => return if (c.app.config.teams) r.fail(422, "Signing in with {s} doesn’t work right now. Try again later.", .{p.name}) else r.fail(422, "The address set for {s} isn’t exactly the one it gives for itself, so signing in with it can’t work. The server’s log shows both.", .{p.name}),
        else => {
            std.log.warn("the OpenID Connect provider doesn't answer: {t}", .{e});
            return r.fail(422, "{s} doesn’t answer. Try again later.", .{p.name});
        },
    };
    const trip: access.Session.Trip = .{ .state = try access.secretText(r), .nonce = try access.secretText(r), .verifier = try access.secretText(r), .link = in.link, .next = in.next, .invite = in.invite, .name = in.name, .color = in.color, .terms = in.terms };
    // Whoever is signed in stays so.
    if (c.session().len > 0 and try c.app.access.session(r, c.session()) != null) {
        try c.app.boards.write(r, access.Access.keepTrip, .{ c.session(), trip });
    } else try signin.begin(c, .{ .trip = trip });
    const url = try r.print("{s}{s}response_type=code&scope=openid&client_id={s}&redirect_uri={s}&state={s}&nonce={s}&code_challenge={s}&code_challenge_method=S256", .{
        found.authorization_endpoint,
        if (std.mem.findScalar(u8, found.authorization_endpoint, '?') == null) "?" else "&",
        try escaped(r, p.id),
        try escaped(r, try std.mem.concat(r.a, u8, &.{ c.app.config.url, callback })),
        trip.state,
        trip.nonce,
        try access.encoded(r, &access.hash(trip.verifier)),
    });
    return main.json(r, .{ .url = url });
}

pub fn unlink(c: *Call) E!Reply {
    try signin.person(c);
    const p = try c.app.boards.change(c.r, c.v.actor.?, "", access.Access.unlink, .{});
    return signin.enter(c, p);
}

/// Where the provider sends the browser back to.
pub fn finish(c: *Call) E!Reply {
    const r = c.r;
    const kept = if (c.session().len > 0) try c.app.access.session(r, c.session()) else null;
    const trip = if (kept) |s| s.trip else null;
    // It works once.
    if (trip != null) try c.app.boards.write(r, access.Access.keepTrip, .{ c.session(), @as(?access.Session.Trip, null) });
    const link = trip != null and trip.?.link;
    const invite = if (trip) |t| t.invite else "";
    const problem: ?[]const u8 = if (check(c, trip)) |_| null else |e| problem: {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        std.log.warn("signing in with OpenID Connect failed: {t} {s}", .{ e, r.message });
        break :problem if (e != error.Known) "failed" else switch (r.status) {
            401 => "not-linked",
            409 => "taken",
            else => "failed",
        };
    };
    const next = if (trip) |t| if (ours(t.next)) t.next else "" else "";
    const to = if (problem) |x| to: {
        const page = if (link) "/settings/you" else if (invite.len > 0) try r.print("/join/{s}", .{try escaped(r, invite)}) else "/sign-in";
        // For another try.
        const again = if (next.len > 0 and !link) try std.mem.concat(r.a, u8, &.{ "&next=", try escaped(r, next) }) else "";
        break :to try r.print("{s}?oidc={s}{s}", .{ page, x, again });
    } else if (link) "/settings/you?oidc=connected" else if (next.len > 0) next else "/";
    try r.headers.append(r.a, .{ .name = "location", .value = to });
    return .{ .status = 303 };
}

/// Whether an address is a page of this app.
fn ours(next: []const u8) bool {
    if (!std.mem.startsWith(u8, next, "/") or std.mem.startsWith(u8, next, "//")) return false;
    for (next) |c| if (c < 0x20 or c == '\\' or c == 0x7f) return false;
    return true;
}

fn check(c: *Call, maybe: ?access.Session.Trip) !void {
    const r = c.r;
    const trip = maybe orelse return error.NothingStarted;
    const p = c.app.config.oidc orelse return error.NotSetUp;
    if (!eql(u8, try c.q.get(r.a, "state"), trip.state)) return error.WrongState;
    if ((try c.q.get(r.a, "error")).len > 0) return error.ProviderRefused;
    const found = try find(&c.app.fetch, r, p);

    var form: std.ArrayList(u8) = .empty;
    try form.print(r.a, "grant_type=authorization_code&code={s}&redirect_uri={s}&code_verifier={s}", .{
        try escaped(r, try c.q.get(r.a, "code")), try escaped(r, try std.mem.concat(r.a, u8, &.{ c.app.config.url, callback })), trip.verifier,
    });
    var authorization: ?[]const u8 = null;
    const basic = for (found.token_endpoint_auth_methods_supported) |x| {
        if (eql(u8, x, "client_secret_basic")) break true;
    } else false;
    if (basic and p.secret.len > 0) {
        const pair = try r.print("{s}:{s}", .{ try escaped(r, p.id), try escaped(r, p.secret) });
        const encoder = std.base64.standard.Encoder;
        authorization = try r.print("Basic {s}", .{encoder.encode(try r.a.alloc(u8, encoder.calcSize(pair.len)), pair)});
    } else {
        try form.print(r.a, "&client_id={s}", .{try escaped(r, p.id)});
        if (p.secret.len > 0) try form.print(r.a, "&client_secret={s}", .{try escaped(r, p.secret)});
    }
    const answer = try c.app.fetch.get(r.a, .{ .url = found.token_endpoint, .form = form.items, .authorization = authorization });
    if (answer.status != 200) return error.CodeRefused;
    const token = (try parse(struct { id_token: []const u8 }, r, answer.body)).id_token;

    // The keys are read each time, which is how a provider can change them at any moment.
    const keys = try c.app.fetch.get(r.a, .{ .url = found.jwks_uri });
    if (keys.status != 200) return error.NoKeys;
    const claims = try passes.token.verify(r.a, token, (try parse(struct { keys: []const std.json.Value }, r, keys.body)).keys, .{
        .issuer = p.issuer,
        .audience = p.id,
        .nonce = trip.nonce,
        .now = @divFloor(r.now().us, 1_000_000),
    });
    const Access = access.Access;
    const who = if (trip.invite.len > 0) joined: {
        const color = if (trip.color.len == 0) null else std.meta.stringToEnum(Access.PersonColor, trip.color) orelse return error.NoSuchColor;
        break :joined try c.app.boards.write(r, Access.join, .{ &c.app.access, p.issuer, trip.invite, Access.Joining{ .name = trip.name, .color = color, .terms = trip.terms, .issuer = p.issuer, .subject = claims.sub } });
    } else if (trip.link) linked: {
        const me = try signin.known(c);
        // Without a password, this is what makes signing in needed from now on.
        break :linked try c.app.boards.change(r, me, "", Access.link, .{ p.issuer, claims.sub });
    } else try c.app.access.linked(r, p.issuer, claims.sub);
    _ = try signin.enter(c, who);
}
