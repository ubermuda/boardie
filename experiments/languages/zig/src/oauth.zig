//! Agents that a person approves in the browser, instead of giving them a key: OAuth 2.1, as MCP
//! describes it. An agent gets a code, and trades it for tokens. All of them are random and mean
//! nothing by themselves. Only their hashes are kept.
const std = @import("std");
const eql = std.mem.eql;
const startsWith = std.mem.startsWith;
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const access = @import("access.zig");
const boards = @import("boards.zig");
const signin = @import("signin.zig");
const description = @import("description.zig");
const network = @import("address").network;
const oidc = @import("oidc.zig");
const R = *rules.Request;
const E = rules.Request.Error;
const Tx = boards.Tx;
const App = main.App;
const Call = main.Call;
const Query = main.Query;
const Reply = main.Reply;

const minute = 60 * 1_000_000;
const code_time = 5 * minute;
const access_seconds = 3600;
const access_time = 60 * minute;
const refresh_time = 365 * 24 * 60 * minute;
/// For the person to answer.
const answer_time = 15 * minute;

/// Describes, for agents, who gives access to /mcp.
pub const resource_path = "/.well-known/oauth-protected-resource/mcp";

/// Everything here is for programs that aren't known yet, so it only counts how often they ask.
pub fn answer(app: *App, r: R, method: []const u8, path: []const u8, q: Query, body: []const u8) E!?Reply {
    if (eql(u8, method, "GET")) {
        if (eql(u8, path, resource_path) or eql(u8, path, "/.well-known/oauth-protected-resource")) return try resource(app, r);
        if (eql(u8, path, "/.well-known/oauth-authorization-server")) return try metadata(app, r);
        if (eql(u8, path, "/oauth/authorize")) return try authorize(app, r, q);
    } else if (eql(u8, method, "POST")) {
        if (eql(u8, path, "/oauth/token")) return try token(app, r, .{ .text = body });
        if (eql(u8, path, "/oauth/revoke")) return try revoke(app, r, .{ .text = body });
        if (eql(u8, path, "/oauth/register")) return try register(app, r, body);
    }
    return null;
}

fn reply(r: R, status: u16, v: anytype) E!Reply {
    try r.headers.append(r.a, .{ .name = "cache-control", .value = "no-store" });
    var out = try main.json(r, v);
    out.status = status;
    return out;
}

const Refusal = struct { @"error": []const u8, error_description: []const u8 };

fn refuse(r: R, status: u16, what: []const u8, why: []const u8) E!Reply {
    return reply(r, status, Refusal{ .@"error" = what, .error_description = why });
}

fn at(app: *App, r: R, path: []const u8) E![]const u8 {
    return std.mem.concat(r.a, u8, &.{ app.config.url, path });
}

fn resource(app: *App, r: R) E!Reply {
    try r.headers.append(r.a, .{ .name = "access-control-allow-origin", .value = "*" });
    return main.json(r, .{
        .resource = try at(app, r, "/mcp"),
        .authorization_servers = &[_][]const u8{app.config.url},
        .bearer_methods_supported = &[_][]const u8{"header"},
        .resource_name = @as([]const u8, "Boardie"),
    });
}

const grant_types = [_][]const u8{ "authorization_code", "refresh_token" };
const none = [_][]const u8{"none"};
const code_only = [_][]const u8{"code"};

fn metadata(app: *App, r: R) E!Reply {
    try r.headers.append(r.a, .{ .name = "access-control-allow-origin", .value = "*" });
    return reply(r, 200, .{
        .issuer = app.config.url,
        .authorization_endpoint = try at(app, r, "/oauth/authorize"),
        .token_endpoint = try at(app, r, "/oauth/token"),
        .registration_endpoint = try at(app, r, "/oauth/register"),
        .revocation_endpoint = try at(app, r, "/oauth/revoke"),
        .response_types_supported = &code_only,
        .response_modes_supported = &[_][]const u8{"query"},
        .grant_types_supported = &grant_types,
        .code_challenge_methods_supported = &[_][]const u8{"S256"},
        .token_endpoint_auth_methods_supported = &none,
        .revocation_endpoint_auth_methods_supported = &none,
        .client_id_metadata_document_supported = true,
        .authorization_response_iss_parameter_supported = true,
    });
}

// Programs

/// A program that asks to connect, as it described itself.
const Client = struct {
    id: []const u8 = "",
    client_name: []const u8 = "",
    redirect_uris: []const []const u8 = &.{},
    /// Whether its description can't be used after its time, even when its server doesn't answer.
    must_ask: bool = false,
};

/// Schemes that do something in the browser itself, or open files.
const unsafe_schemes = [_][]const u8{ "javascript", "data", "vbscript", "blob", "file", "filesystem", "about", "view-source", "ws", "wss", "ftp", "chrome", "intent" };

const Url = struct {
    text: []const u8,
    uri: std.Uri,
    host: []const u8,

    /// An address in plain characters only. Browsers read some others in their own way.
    fn parse(text: []const u8) ?Url {
        for (text) |c| if (c <= ' ' or c >= 0x7f or c == '\\' or c == '#') return null;
        const uri = std.Uri.parse(text) catch return null;
        const host = if (uri.host) |h| switch (h) {
            inline else => |s| s,
        } else "";
        if (std.mem.findScalar(u8, host, '%') != null) return null;
        return .{ .text = text, .uri = uri, .host = if (startsWith(u8, host, "[")) network.withoutPort(host) else host };
    }

    fn is(u: Url, scheme: []const u8) bool {
        return std.ascii.eqlIgnoreCase(u.uri.scheme, scheme);
    }

    fn loopback(u: Url) bool {
        if (std.ascii.eqlIgnoreCase(u.host, "localhost")) return true;
        const a = network.Address.parse(u.host) orelse return false;
        return a.loopback();
    }

    /// Whether a browser may be sent there with a code.
    fn safe(u: Url) bool {
        if (u.is("https")) return u.host.len > 0 and u.uri.user == null and u.uri.password == null;
        if (u.is("http")) return u.loopback() and u.uri.user == null and u.uri.password == null;
        for (unsafe_schemes) |s| if (u.is(s)) return false;
        // Windows opens its own programs with ms- and search-ms, and passes them what comes after.
        if (std.ascii.startsWithIgnoreCase(u.uri.scheme, "ms-") or std.ascii.startsWithIgnoreCase(u.uri.scheme, "search")) return false;
        return u.uri.scheme.len > 0 and startsWith(u8, u.text[u.uri.scheme.len..], ":/");
    }

    fn part(c: ?std.Uri.Component) []const u8 {
        return switch (c orelse return "") {
            inline else => |s| s,
        };
    }

    /// Whether this is an address that was registered. A program on the person's own computer
    /// listens on any port.
    fn fits(u: Url, registered: []const u8) bool {
        if (eql(u8, u.text, registered)) return true;
        const x = parse(registered) orelse return false;
        return u.is("http") and x.is("http") and u.loopback() and u.uri.user == null and u.uri.password == null and std.ascii.eqlIgnoreCase(u.host, x.host) and
            eql(u8, part(u.uri.path), part(x.uri.path)) and eql(u8, part(u.uri.query), part(x.uri.query));
    }
};

/// Lets any program introduce itself. That gives it nothing yet: the person still has to approve it.
fn register(app: *App, r: R, body: []const u8) E!Reply {
    const invalid = "invalid_client_metadata";
    if (body.len > 16 << 10) return refuse(r, 400, invalid, "The body must be JSON, and at most 16 KB.");
    const sent = try rules.mended(r.a, body);
    if (!try rules.fitting(Client, r.a, sent)) return refuse(r, 400, invalid, "The body must be JSON, and at most 16 KB.");
    var c = std.json.parseFromSliceLeaky(Client, r.a, sent, .{ .ignore_unknown_fields = true }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(r, 400, invalid, "The body must be JSON, and at most 16 KB."),
    };
    if (c.redirect_uris.len == 0) return refuse(r, 400, "invalid_redirect_uri", "At least one redirect URI is needed.");
    var native = false;
    for (c.redirect_uris) |x| {
        const u = Url.parse(x);
        if (u == null or !u.?.safe()) return refuse(r, 400, "invalid_redirect_uri", "Redirect URIs must use https, a loopback address, or a scheme of the app’s own.");
        native = native or !u.?.is("https");
    }
    if (std.mem.findScalar(u8, c.client_name, 0) != null) return refuse(r, 400, invalid, "The name contains characters that can’t be saved.");
    c.id = try r.print("app_{s}", .{try access.secretText(r)});
    const now = r.now();
    try app.boards.write(r, saveClient, .{ c, now });
    return reply(r, 201, .{
        .client_id = c.id,
        .client_id_issued_at = @divFloor(now.us, 1_000_000),
        .client_name = c.client_name,
        .redirect_uris = c.redirect_uris,
        .grant_types = &grant_types,
        .response_types = &code_only,
        .token_endpoint_auth_method = @as([]const u8, "none"),
        .application_type = @as([]const u8, if (native) "native" else "web"),
    });
}

fn saveClient(t: *Tx, c: Client, now: m.Time) E!void {
    const kept = try rules.json(t.r.a, .{ .client_name = c.client_name, .redirect_uris = c.redirect_uris });
    try store.insertClient(t.c, t.r, c.id, kept, now);
    try store.pruneClients(t.c, t.r, .{ .us = now.us - 30 * 24 * 60 * minute });
}

/// The program with an ID, or null when nobody knows it.
fn client(app: *App, r: R, id: []const u8) E!?Client {
    if (startsWith(u8, id, "https://")) return described(app, r, id) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else null;
    const text = text: {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        break :text try store.client(c, r, id) orelse return null;
    };
    return known(r, id, text);
}

fn known(r: R, id: []const u8, text: []const u8) ?Client {
    var c = std.json.parseFromSliceLeaky(Client, r.a, text, .{ .ignore_unknown_fields = true }) catch return null;
    c.id = id;
    return c;
}

/// For how long a description can be used after its time, when its server doesn't answer.
const grace = 24 * 60 * minute;

const Trouble = error{
    /// It isn't there, or not right.
    NoProgram,
    /// Its server can't be asked now.
    NotNow,
};

/// A program that is known by its web address, and what it says about itself there.
fn described(app: *App, r: R, id: []const u8) (E || Trouble)!Client {
    const u = Url.parse(id) orelse return error.NoProgram;
    if (!u.safe() or id.len > 1000 or !plain(id, Url.part(u.uri.path))) return error.NoProgram;
    const found = found: {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        break :found try store.document(c, r, id);
    };
    const now = r.now();
    if (found) |d| if (d.expires_at.us > now.us) if (known(r, id, d.record)) |c| return c;
    return look(app, r, id, u.host) catch |e| {
        const d = found orelse return e;
        if (e == error.NoProgram) try app.boards.write(r, dropDocument, .{id});
        const c = known(r, id, d.record) orelse return e;
        return if (e != error.NotNow or d.expires_at.us + grace <= now.us or c.must_ask) e else c;
    };
}

/// Whether an address can only be read in one way, and has a path that leads to one place.
fn plain(id: []const u8, path: []const u8) bool {
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, id, i, '%')) |sign| : (i = sign + 3) {
        if (sign + 3 > id.len or !std.ascii.isHex(id[sign + 1]) or !std.ascii.isHex(id[sign + 2])) return false;
    }
    if (path.len < 2) return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        var dots: usize = 0;
        var rest = part;
        while (rest.len > 0) : (dots += 1) {
            rest = if (rest[0] == '.') rest[1..] else if (std.ascii.startsWithIgnoreCase(rest, "%2e")) rest[3..] else break;
        }
        if (rest.len == 0 and (dots == 1 or dots == 2)) return false;
    }
    return true;
}

test plain {
    const t = std.testing;
    for ([_][]const u8{ "/c.json", "/.well-known/c.json", "/a%20b/c...", "/.../x", "/x/" }) |s| try t.expect(plain(s, s));
    for ([_][]const u8{ "", "/", "/a/../c", "/a/%2E%2e/c", "/./c", "/c%2", "/c%zz", "/a/." }) |s| try t.expect(!plain(s, s));
}

/// Reads what a program says about itself.
fn look(app: *App, r: R, id: []const u8, host: []const u8) (E || Trouble)!Client {
    // As long as the Go server's library waits, and as much as it reads.
    const got = app.fetch.get(r.a, .{ .url = id, .stranger = true, .limit = 5 << 10, .seconds = 5 }) catch |e| {
        std.log.warn("an agent’s description at {s} can't be read: {t}", .{ id, e });
        return if (e == error.TooLarge) error.NoProgram else error.NotNow;
    };
    if (got.status == 408 or got.status == 429 or got.status >= 500) return error.NotNow;
    if (got.status != 200 or !isJson(got.kind)) return error.NoProgram;
    const d = description.read(r.a, id, try rules.mended(r.a, got.body)) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotUsable => return error.NoProgram,
        error.AnotherProgram => {
            // So whoever has access from this address may not be the same any more.
            try app.boards.write(r, endClient, .{id});
            return error.NoProgram;
        },
    };
    if (d.redirect_uris.len == 0 or std.mem.findScalar(u8, d.client_name, 0) != null) return error.NoProgram;
    for (d.redirect_uris) |x| if (!(Url.parse(x) orelse return error.NoProgram).safe()) return error.NoProgram;
    const c: Client = .{ .id = id, .client_name = d.client_name, .redirect_uris = d.redirect_uris };
    try app.boards.write(r, saveDocument, .{ c, try std.ascii.allocLowerString(r.a, network.site(host)), Lasts.read(got.cache) });
    return c;
}

fn isJson(kind: []const u8) bool {
    const k = std.mem.trim(u8, kind[0 .. std.mem.findScalar(u8, kind, ';') orelse kind.len], " \t");
    return std.ascii.eqlIgnoreCase(k, "application/json") or (std.ascii.startsWithIgnoreCase(k, "application/") and std.ascii.endsWithIgnoreCase(k, "+json"));
}

/// How long a description may be kept, from its cache-control header.
const Lasts = struct {
    keep: bool = true,
    must_ask: bool = false,
    seconds: i64 = 3600,

    fn read(header: []const u8) Lasts {
        var out: Lasts = .{};
        var shared = false;
        var never = false;
        var it = std.mem.splitScalar(u8, header, ',');
        while (it.next()) |x| {
            const part = std.mem.trim(u8, x, " \t");
            const eq = std.mem.findScalar(u8, part, '=') orelse part.len;
            const name = part[0..eq];
            const n = std.fmt.parseInt(u32, std.mem.trim(u8, part[@min(eq + 1, part.len)..], "\" "), 10) catch 0;
            const is = std.ascii.eqlIgnoreCase;
            if (is(name, "no-store") or (is(name, "private") and eq == part.len)) out.keep = false;
            if (is(name, "no-cache") and eq == part.len) never = true;
            if (is(name, "must-revalidate") or is(name, "proxy-revalidate")) out.must_ask = true;
            if (is(name, "max-age") and !shared) out.seconds = n;
            if (is(name, "s-maxage")) {
                shared = true;
                out.must_ask = true;
                out.seconds = n;
            }
        }
        if (never) out = .{ .keep = out.keep, .must_ask = true, .seconds = 0 };
        out.seconds = @min(out.seconds, 24 * 3600);
        return out;
    }
};

test Lasts {
    const t = std.testing;
    try t.expectEqual(Lasts{}, Lasts.read(""));
    try t.expectEqual(Lasts{ .seconds = 60 }, Lasts.read("public, Max-Age=60"));
    try t.expectEqual(Lasts{ .seconds = 24 * 3600 }, Lasts.read("max-age=99999999"));
    try t.expectEqual(Lasts{ .seconds = 5, .must_ask = true }, Lasts.read("s-maxage=5, max-age=60"));
    try t.expectEqual(Lasts{ .seconds = 0, .must_ask = true }, Lasts.read("no-cache, max-age=60"));
    try t.expect(!Lasts.read("no-store").keep);
}

fn saveDocument(t: *Tx, c: Client, domain: []const u8, lasts: Lasts) E!void {
    const now = t.r.now();
    try store.pruneDocuments(t.c, t.r, .{ .us = now.us - grace });
    if (!lasts.keep) return dropDocument(t, c.id);
    // Nobody can fill the database from one domain.
    if (try store.document(t.c, t.r, c.id) == null and try store.documentsOf(t.c, t.r, domain) >= 100) return;
    const all = try rules.json(t.r.a, .{ .client_name = c.client_name, .redirect_uris = c.redirect_uris, .must_ask = lasts.must_ask });
    try store.saveDocument(t.c, t.r, c.id, domain, all, .{ .us = now.us + lasts.seconds * 1_000_000 });
}

fn dropDocument(t: *Tx, id: []const u8) E!void {
    try store.deleteDocument(t.c, t.r, id);
}

fn endClient(t: *Tx, id: []const u8) E!void {
    try store.endClient(t.c, t.r, id);
}

// Asking

/// Far more than agents send, in bytes.
const most_query = 8 << 10;

/// The parts of a request that mean something here. Only they are kept.
const used = [_][]const u8{ "client_id", "redirect_uri", "response_type", "response_mode", "scope", "state", "code_challenge", "code_challenge_method", "resource" };

const Request = struct {
    client: Client,
    redirect: Url,
    state: []const u8,
    challenge: []const u8,
    reads: bool,
    resources: []const []const u8,
    /// What is wrong with it, for the agent.
    wrong: ?Refusal = null,

    /// Where the browser goes with an answer.
    fn back(q: Request, app: *App, r: R, answered: []const u8) E![]const u8 {
        const join = if (std.mem.findScalar(u8, q.redirect.text, '?') == null) "?" else "&";
        const state = if (q.state.len > 0) try r.print("&state={s}", .{try oidc.escaped(r, q.state)}) else "";
        return r.print("{s}{s}{s}{s}&iss={s}", .{ q.redirect.text, join, answered, state, try oidc.escaped(r, app.config.url) });
    }

    fn refused(q: Request, app: *App, r: R, x: Refusal) E![]const u8 {
        return q.back(app, r, try r.print("error={s}&error_description={s}", .{ x.@"error", try oidc.escaped(r, x.error_description) }));
    }
};

/// Whether the tokens may be for an address: this app, or its MCP.
fn ours(app: *App, target: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, std.mem.trimEnd(u8, target, "/"), app.config.url) orelse return false;
    return rest.len == 0 or eql(u8, rest, "/mcp");
}

/// Reads a request to connect. It is null when there is nowhere safe to send the browser back to.
fn read(app: *App, r: R, q: Query) E!?Request {
    const c = try client(app, r, try q.get(r.a, "client_id")) orelse return null;
    const given = try q.get(r.a, "redirect_uri");
    const to = Url.parse(if (given.len > 0) given else if (c.redirect_uris.len == 1) c.redirect_uris[0] else "") orelse return null;
    for (c.redirect_uris) |x| {
        if (to.fits(x)) break;
    } else return null;
    if (!to.safe()) return null;

    var resources: std.ArrayList([]const u8) = .empty;
    var it = q;
    while (try it.next(r.a)) |p| if (eql(u8, p[0], "resource")) try resources.append(r.a, p[1]);
    var reads = false;
    var writes = false;
    var scopes = std.mem.tokenizeScalar(u8, try q.get(r.a, "scope"), ' ');
    while (scopes.next()) |s| {
        reads = reads or eql(u8, s, "read");
        writes = writes or eql(u8, s, "write");
    }
    var out: Request = .{
        .client = c,
        .redirect = to,
        .state = try q.get(r.a, "state"),
        .challenge = try q.get(r.a, "code_challenge"),
        .reads = reads and !writes,
        .resources = resources.items,
    };
    const mode = try q.get(r.a, "response_mode");
    if (!eql(u8, try q.get(r.a, "response_type"), "code")) {
        out.wrong = .{ .@"error" = "unsupported_response_type", .error_description = "Only the response type code works here." };
    } else if (mode.len > 0 and !eql(u8, mode, "query")) {
        out.wrong = .{ .@"error" = "unsupported_response_mode", .error_description = "Only the response mode query works here." };
    } else if (out.challenge.len != 43 or !eql(u8, try q.get(r.a, "code_challenge_method"), "S256")) {
        out.wrong = .{ .@"error" = "invalid_request", .error_description = "A code_challenge with the method S256 is needed." };
    } else for (out.resources) |x| if (!ours(app, x)) {
        out.wrong = .{ .@"error" = "invalid_target", .error_description = "This app only gives access to itself." };
    };
    return out;
}

/// Keeps the request, and asks the person.
fn authorize(app: *App, r: R, q: Query) E!Reply {
    const id = try access.secretText(r);
    const asked = if (q.text.len > most_query) null else try read(app, r, q);
    var to = try r.print("/approve?request={s}", .{id});
    if (asked) |x| {
        if (x.wrong) |wrong| {
            // Nobody has signed in yet, and anyone can publish an agent with a web address. It would get a
            // link here that leads to its own site.
            if (!startsWith(u8, x.client.id, "https://")) {
                to = try x.refused(app, r, wrong);
            } else {
                // Connecting again doesn't solve a wrong address for this app, so the page says that instead.
                if (eql(u8, wrong.@"error", "invalid_target")) to = "/approve?wrong=address";
                std.log.warn("an agent’s request to connect was refused: {s}", .{wrong.error_description});
            }
        } else {
            var kept: std.ArrayList(u8) = .empty;
            var it = q;
            while (try it.next(r.a)) |p| for (used) |name| if (eql(u8, p[0], name)) {
                try kept.print(r.a, "{s}{s}={s}", .{ if (kept.items.len > 0) "&" else "", name, try oidc.escaped(r, p[1]) });
            };
            try app.boards.write(r, saveRequest, .{ id, kept.items });
        }
    } else std.log.warn("an agent’s request to connect was refused: it isn't known, or the address to go back to isn't its own", .{});
    // Without a safe address to go back to, the page says that the request can't be used.
    try r.headers.append(r.a, .{ .name = "cache-control", .value = "no-store" });
    try r.headers.append(r.a, .{ .name = "location", .value = to });
    return .{ .status = 303 };
}

fn saveRequest(t: *Tx, id: []const u8, query: []const u8) E!void {
    const now = t.r.now();
    try store.insertRequest(t.c, t.r, id, query, .{ .us = now.us + answer_time });
    try store.pruneRequests(t.c, t.r, now);
}

// Approving

const expired = "This request has expired. Connect again from your agent.";

fn waiting(c: *Call, id: []const u8) E!Request {
    const query = query: {
        const db = try c.app.boards.db.read(c.r);
        defer c.app.boards.db.done(c.r, db);
        break :query try store.request(db, c.r, id, c.r.now());
    } orelse return c.r.fail(404, expired, .{});
    const x = try read(c.app, c.r, .{ .text = query }) orelse return c.r.fail(404, expired, .{});
    return if (x.wrong == null) x else c.r.fail(404, expired, .{});
}

pub fn asking(c: *Call, id: []const u8) E!Reply {
    try signin.person(c);
    const r = c.r;
    const x = try waiting(c, id);
    const u = x.redirect;
    const site = if (!u.is("https") and !u.is("http"))
        try r.print("the app that opens {s} links", .{u.uri.scheme})
    else if (u.loopback()) "an app on this computer" else if (u.uri.port) |port| try r.print("{s}:{d}", .{ u.host, port }) else u.host;
    const name = try rules.joined(r.a, x.client.client_name);
    return main.json(r, .{ .name = if (name.len > 0) rules.atMost(name, 80) else "Agent", .site = site, .readOnly = x.reads });
}

const Answer = struct { approve: bool, name: []const u8 = "", readOnly: ?bool = null };

/// Connects the agent, or refuses it, and says where to send the browser.
pub fn decide(c: *Call, id: []const u8) E!Reply {
    try signin.person(c);
    const r = c.r;
    const in = try c.take(Answer);
    const x = try waiting(c, id);
    if (!in.approve) {
        try c.app.boards.write(r, endRequest, .{id});
        return main.json(r, .{ .url = try x.refused(c.app, r, .{ .@"error" = "access_denied", .error_description = "The person who owns the boards said no." }) });
    }
    const code = try access.secretText(r);
    try c.app.boards.change(r, c.v.actor.?, "", approve, .{ x, id, in.name, in.readOnly orelse x.reads, code });
    return main.json(r, .{ .url = try x.back(c.app, r, try r.print("code={s}", .{code})) });
}

fn endRequest(t: *Tx, id: []const u8) E!void {
    if (try store.deleteRequest(t.c, t.r, id, t.r.now()) == 0) return t.r.fail(404, expired, .{});
}

/// What is kept with a code and with tokens.
const Kept = struct {
    redirect: []const u8 = "",
    challenge: []const u8 = "",
    resources: []const []const u8 = &.{},
    /// What the Go server calls them.
    grantedResource: ?[]const []const u8 = null,

    fn read(r: R, g: store.Grant) ?Kept {
        var k = std.json.parseFromSliceLeaky(Kept, r.a, g.data, .{ .ignore_unknown_fields = true }) catch return null;
        if (k.grantedResource) |x| k.resources = x;
        k.grantedResource = null;
        return k;
    }
};

fn approve(t: *Tx, x: Request, id: []const u8, name: []const u8, reads: bool, code: []const u8) E!void {
    const g = try access.Access.approveAgent(t, name, x.client.client_name, reads);
    try endRequest(t, id);
    try store.approveClient(t.c, t.r, x.client.id);
    const grant: store.Grant = .{ .request = try t.r.newId(), .client = x.client.id, .agent = g.id, .data = try rules.json(t.r.a, Kept{ .redirect = x.redirect.text, .challenge = x.challenge, .resources = x.resources }), .active = true, .expires = undefined };
    try put(t, "code", code, grant, code_time);
}

fn put(t: *Tx, kind: []const u8, secret: []const u8, g: store.Grant, lasts: i64) E!void {
    var x = g;
    x.expires = .{ .us = t.r.now().us + lasts };
    try store.insertGrant(t.c, t.r, kind, try signature(t.r, secret), x);
}

fn signature(r: R, secret: []const u8) E![]const u8 {
    return access.encoded(r, &access.hash(secret));
}

/// The same for an access or refresh token, which can also be from the Go server.
fn tokenSignature(app: *App, r: R, secret: []const u8) E![]const u8 {
    if (signedByGo(&app.oauth_secret, secret)) |s| return access.encoded(r, &s);
    return signature(r, secret);
}

/// Tokens of the Go server are 32 random bytes, a dot, and what the secret of this install makes of them, which is
/// also what it kept. So that alone, from a copy of the database, is no token. Null for any other.
fn signedByGo(key: *const [32]u8, token_text: []const u8) ?[32]u8 {
    const Hmac = std.crypto.auth.hmac.Hmac(std.crypto.hash.sha2.Sha512_256);
    const decoder = std.base64.url_safe_no_pad.Decoder;
    // Both parts have 43 characters.
    if (token_text.len != 87 or token_text[43] != '.') return null;
    var random: [32]u8 = undefined;
    var given: [32]u8 = undefined;
    decoder.decode(&random, token_text[0..43]) catch return null;
    decoder.decode(&given, token_text[44..]) catch return null;
    var right: [32]u8 = undefined;
    Hmac.create(&right, &random, key);
    return if (std.crypto.timing_safe.eql([32]u8, right, given)) right else null;
}

test signedByGo {
    const t = std.testing;
    var key: [32]u8 = undefined;
    for (&key, 0..) |*b, i| b.* = @intCast(i);
    const good = "dGhlIGtleSBvZiBhIHRva2VuLCAzMiBieXRlcy4uLi4.Tp5KOr5TXD05r0Gy310qSZbs3HldhM6yiNmZaWIucXo";
    try t.expect(signedByGo(&key, good) != null);
    try t.expectEqual(null, signedByGo(&@splat(0), good));
    for (0..good.len) |i| {
        var bad = good.*;
        bad[i] = if (bad[i] == 'A') 'B' else 'A';
        try t.expectEqual(null, signedByGo(&key, &bad));
        try t.expectEqual(null, signedByGo(&key, good[0..i]));
    }
    try t.expectEqual(null, signedByGo(&key, good ++ "="));
}

// Tokens

const Tokens = struct { access_token: []const u8, token_type: []const u8 = "bearer", expires_in: i64 = access_seconds, refresh_token: []const u8 };
const Outcome = union(enum) { given: Tokens, refused: Refusal };

fn no(comptime what: []const u8, comptime why: []const u8) Outcome {
    return .{ .refused = .{ .@"error" = what, .error_description = why } };
}

fn token(app: *App, r: R, q: Query) E!Reply {
    if (try stillThere(app, r, q)) |no_more| return no_more;
    // Refusals are kept too: a code or token that is used twice ends them all.
    return switch (try app.boards.write(r, trade, .{ app, q })) {
        .given => |x| reply(r, 200, x),
        .refused => |x| reply(r, 400, x),
    };
}

/// A program that is known by its web address has to be there still, and be the same. That can take a
/// while, so it is looked up before anything is changed, and only for whoever has something to trade.
fn stillThere(app: *App, r: R, q: Query) E!?Reply {
    const id = try q.get(r.a, "client_id");
    if (!startsWith(u8, id, "https://")) return null;
    const refresh = eql(u8, try q.get(r.a, "grant_type"), "refresh_token");
    const sign = if (refresh) try tokenSignature(app, r, try q.get(r.a, "refresh_token")) else try signature(r, try q.get(r.a, "code"));
    const g = found: {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        break :found try store.grant(c, r, if (refresh) "refresh" else "code", sign) orelse return null;
    };
    if (!g.active or !eql(u8, g.client, id)) return null;
    _ = described(app, r, id) catch |e| switch (e) {
        error.NoProgram => return try refuse(r, 400, "invalid_client", "The agent’s description can’t be used."),
        error.NotNow => return try refuse(r, 503, "temporarily_unavailable", "The agent’s description can’t be read now. Try again later."),
        else => |x| return x,
    };
    return null;
}

fn trade(t: *Tx, app: *App, q: Query) E!Outcome {
    const r = t.r;
    const kind = try q.get(r.a, "grant_type");
    const refresh = eql(u8, kind, "refresh_token");
    if (!refresh and !eql(u8, kind, "authorization_code")) return no("unsupported_grant_type", "Only a code or a refresh token can be traded here.");
    const wrong = no("invalid_grant", "This code or token doesn’t work, or not any more. Connect again.");
    const from = if (refresh) "refresh" else "code";
    const sign = if (refresh) try tokenSignature(app, r, try q.get(r.a, "refresh_token")) else try signature(r, try q.get(r.a, "code"));
    const g = try store.grant(t.c, r, from, sign) orelse return wrong;
    if (!eql(u8, g.client, try q.get(r.a, "client_id"))) return wrong;
    if (!g.active) {
        // It may be stolen, and nobody can tell who used it first.
        try end(t, g.request);
        return wrong;
    }
    if (g.expires.us <= r.now().us) return wrong;
    const kept = Kept.read(r, g) orelse return wrong;
    if (!refresh) {
        const redirect = try q.get(r.a, "redirect_uri");
        if (redirect.len > 0 and !eql(u8, redirect, kept.redirect)) return wrong;
        const verifier = try q.get(r.a, "code_verifier");
        if (verifier.len < 43 or verifier.len > 128 or !eql(u8, try signature(r, verifier), kept.challenge)) return wrong;
    }
    var it = q;
    while (try it.next(r.a)) |p| if (eql(u8, p[0], "resource")) {
        for (kept.resources) |x| {
            if (eql(u8, std.mem.trimEnd(u8, x, "/"), std.mem.trimEnd(u8, p[1], "/"))) break;
        } else if (kept.resources.len > 0 or !ours(app, p[1])) return no("invalid_target", "The access isn’t for that address.");
    };

    try store.useGrant(t.c, r, from, sign);
    try store.deleteGrants(t.c, r, "access", g.request);
    // The dot tells it apart from a key.
    const out: Tokens = .{ .access_token = try r.print("a.{s}", .{try access.secretText(r)}), .refresh_token = try access.secretText(r) };
    var next = g;
    next.data = try rules.json(r.a, Kept{ .resources = kept.resources });
    try put(t, "access", out.access_token, next, access_time);
    try put(t, "refresh", out.refresh_token, next, refresh_time);
    try store.pruneGrants(t.c, r, r.now());
    t.recheck = true;
    return .{ .given = out };
}

/// Ends all access that came from one approval.
fn end(t: *Tx, request: []const u8) E!void {
    try store.deleteGrants(t.c, t.r, "access", request);
    try store.endGrants(t.c, t.r, "refresh", request);
    t.recheck = true;
}

fn revoke(app: *App, r: R, q: Query) E!Reply {
    try app.boards.write(r, giveUp, .{ app, q });
    // It says the same for a token that isn't there.
    return .{};
}

fn giveUp(t: *Tx, app: *App, q: Query) E!void {
    const sign = try tokenSignature(app, t.r, try q.get(t.r.a, "token"));
    for ([_][]const u8{ "access", "refresh" }) |kind| {
        const g = try store.grant(t.c, t.r, kind, sign) orelse continue;
        if (eql(u8, g.client, try q.get(t.r.a, "client_id"))) try end(t, g.request);
    }
}

/// Who an access token belongs to. One that is only for MCP doesn't work for the rest of the API.
pub fn check(app: *App, r: R, secret: []const u8, whole_app: bool) E!boards.Actor {
    const sign = try tokenSignature(app, r, secret);
    const g = found: {
        const c = try app.boards.db.read(r);
        defer app.boards.db.done(r, c);
        break :found try store.grant(c, r, "access", sign);
    };
    if (g == null or !g.?.active or g.?.expires.us <= r.now().us) return r.fail(401, "This access has ended. Connect again.", .{});
    if (whole_app) {
        const kept = Kept.read(r, g.?) orelse Kept{};
        for (kept.resources) |x| {
            if (eql(u8, std.mem.trimEnd(u8, x, "/"), app.config.url)) break;
        } else return r.fail(401, "This access is only for MCP.", .{});
    }
    return app.access.checkAgent(r, g.?.agent);
}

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
