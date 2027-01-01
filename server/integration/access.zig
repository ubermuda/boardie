//! Sign-in, permissions, browser trust and revocation, tested over HTTP.
const std = @import("std");
const h = @import("h.zig");
const oauth = @import("clients.zig");
const files = @import("files.zig");
const Box = @import("mail.zig").Box;
const Provider = @import("provider.zig").Provider;
const Mock = @import("provider.zig").Mock;
const Reply = @import("provider.zig").Reply;
const S = h.S;
const V = h.V;
const Client = h.Client;
const Server = h.Server;
const fmt = h.fmt;
const expect = h.expect;
const eq = h.eq;
const equal = h.equal;
const has = h.has;
const str = h.str;
const flag = h.flag;
const field = h.field;
const rows = h.rows;
const list = h.list;
const email = h.email;
const password = h.password;
const home = h.home;
const outside = h.outside;
const empty = V{ .object = .empty };
const right = .{ .email = email, .password = password };
const wrong = .{ .email = email, .password = "wrong password" };
const eve = .{ .email = "eve@example.com", .password = password };
const skip = .{ .localSignIn = "skip" };
const ask = .{ .localSignIn = "ask" };
const yes = .{ .hiddenIsLocal = true };
const no = .{ .hiddenIsLocal = false };
const docker = "172.30.0.1";
const connected = "/settings/you?oidc=connected";
const notLinked = "/sign-in?oidc=not-linked";
const failed = "/sign-in?oidc=failed";
const sessionPath = "/api/v1/session";
const settings = "/api/v1/settings/sign-in";
const pass = "/api/v1/password";
const reset = pass ++ "/reset";
const boards = "/api/v1/boards";
const agents = "/api/v1/agents";
const people = "/api/v1/people";
const invites = "/api/v1/invites";
const oidc = "/api/v1/oidc";
const setupSkip = "/api/v1/setup/skip";
const crossSite = &[_]h.Pair{ .{ "Sec-Fetch-Site", "cross-site" }, .{ "Origin", "https://evil.example" } };
const noProxy = &[_]h.Pair{.{ "BOARDIE_TRUSTED_PROXIES", "" }};
const limit = &[_]h.Pair{.{ "BOARDIE_REQUESTS_PER_MINUTE", "20" }};

fn start() !*Server {
    return h.start(&.{});
}
fn at(path: S, key: S, suffix: S) S {
    return fmt("{s}/{s}{s}", .{ path, key, suffix });
}
fn idOf(v: V) S {
    return str(v, "id");
}
fn get(cl: *Client, path: S) !V {
    return cl.ok("GET", path, null);
}
fn session(cl: *Client) !V {
    return get(cl, sessionPath);
}
fn me(cl: *Client) !V {
    return field(try session(cl), "person");
}
fn want(cl: *Client, state: S) !void {
    try equal(state, str(try session(cl), "state"));
}
fn pick(cl: *Client, name: S) !*Client {
    for (rows(try session(cl), "people")) |p| if (eq(str(p, "name"), name)) {
        _ = try cl.ok("POST", at(people, idOf(p), "/pick"), null);
        return cl;
    };
    return error.NoSuchPerson;
}
fn person(cl: *Client, name: S) !V {
    for (list(try get(cl, people))) |p| if (eq(str(p, "name"), name)) return p;
    return error.NoSuchPerson;
}
fn trusting(s: *Server) !*Client {
    const owner = s.from(home);
    _ = try owner.ok("POST", setupSkip, null);
    _ = try owner.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
    return owner;
}
fn newLinda(s: *Server) !*Client {
    const cl = s.from("192.168.1.30");
    _ = try cl.ok("POST", people, .{ .name = "Linda", .color = "rose" });
    return cl;
}
fn invite(cl: *Client, name: S) !struct { S, S } {
    const v = try cl.ok("POST", invites, .{ .name = name });
    const code = std.mem.cutPrefix(u8, str(v, "url"), fmt("{s}/join/", .{cl.server.url})) orelse return error.BadURL;
    try expect(code.len == 19);
    return .{ idOf(field(v, "person")), code };
}
fn tokenIn(s: *Server, text: S) !S {
    const i = std.mem.find(u8, text, s.url) orelse return error.NoLink;
    var parts = std.mem.tokenizeAny(u8, text[i..], " \r\n\t");
    const link = parts.next() orelse return error.NoLink;
    const j = std.mem.findScalar(u8, link, '#') orelse return error.NoToken;
    try expect(j + 1 < link.len);
    return link[j + 1 ..];
}
fn resetToken(s: *Server) !S {
    const r = try s.command(&.{"reset-password"});
    try expect(r.code == 0);
    return tokenIn(s, r.out);
}
fn login(cl: *Client) !*Client {
    _ = try cl.ok("POST", sessionPath, right);
    return cl;
}
fn ends(ch: *h.Stream) !void {
    _ = ch.nextMs(3000) catch |err| switch (err) {
        error.Closed => return,
        else => return err,
    };
    return error.UnexpectedEvent;
}

pub fn TestFirstRunAndSignIn() !void {
    const s = try start();
    const c = s.from(outside);
    try want(c, "setup");
    _ = try c.fails(422, "POST", "/api/v1/setup", .{ .email = "nope", .password = password });
    _ = try c.fails(422, "POST", "/api/v1/setup", .{ .email = email, .password = "short" });
    try want(try s.setup(), "open");
    try want(c, "signed-out");
    _ = try c.fails(409, "POST", "/api/v1/setup", eve);
    _ = try c.fails(401, "POST", sessionPath, wrong);
    _ = try c.fails(401, "POST", sessionPath, eve);
    try want(c, "signed-out");
    _ = try c.ok("POST", sessionPath, .{ .email = "Sam@Example.com ", .password = password });
    try want(c, "open");
    _ = try c.ok("DELETE", sessionPath, null);
    try want(c, "signed-out");
}

pub fn TestGuessingIsSlowedDown() !void {
    const s = try start();
    _ = try s.setup();
    const c = s.from("198.51.100.4");
    for (0..10) |_| {
        _ = try c.fails(401, "POST", sessionPath, wrong);
    }
    _ = try c.fails(429, "POST", sessionPath, right);
    _ = try login(s.from(home));
}

pub fn TestKnownBrowsersHaveTheirOwnAttempts() !void {
    const s = try h.start(noProxy);
    const owner = try s.setup();
    try want(owner, "open");
    _ = try owner.ok("DELETE", sessionPath, null);
    const stranger = s.from("198.51.100.4");
    for (0..10) |_| _ = try stranger.send("POST", sessionPath, wrong);
    _ = try stranger.fails(429, "POST", sessionPath, right);
    try want(try login(owner), "open");
    _ = try owner.ok("DELETE", sessionPath, null);
    _ = try owner.fails(401, "GET", boards, null);
    stranger.setCookie("boardie-known", "MADEUP.MADEUP");
    _ = try stranger.fails(429, "POST", sessionPath, right);
    for (0..10) |_| _ = try owner.send("POST", sessionPath, wrong);
    _ = try owner.fails(429, "POST", sessionPath, right);
    try expect(std.mem.count(u8, s.logs(), "BOARDIE_TRUSTED_PROXIES") == 1);
}

pub fn TestNothingWorksWithoutSigningIn() !void {
    const s = try start();
    const owner = try s.setup();
    // An invalid key must never fall back to the signed-in browser.
    owner.head = &.{.{ "Authorization", "Bearer kb_nope" }};
    const open = [_]S{ "get-session", "create-account", "skip-account", "sign-in", "sign-out", "forgot-password", "reset-password", "start-oidc", "pick-person", "add-yourself", "get-invite", "join", "get-picture", "get-seats", "follow-seats", "decline-invite", "ask-for-seat", "join-waiting-list", "leave-waiting-list" };
    const paths = field(try get(s.from(outside), "/api/openapi.json"), "paths");
    const id = "0198c0de-0000-7000-8000-000000000000";
    var checked: usize = 0;
    var it = paths.object.iterator();
    while (it.next()) |entry| {
        const path = try std.mem.replaceOwned(u8, h.a, try std.mem.replaceOwned(u8, h.a, entry.key_ptr.*, "{id}", id), "{person}", id);
        var methods = entry.value_ptr.object.iterator();
        calls: while (methods.next()) |method| {
            for (open) |op| if (eq(op, str(method.value_ptr.*, "operationId"))) continue :calls;
            checked += 1;
            const verb = try std.ascii.allocUpperString(h.a, method.key_ptr.*);
            for ([_]*Client{ s.from(outside), s.from(home), s.withKey("kb_nope"), s.withKey("nope"), owner }) |c| _ = try c.fails(401, verb, path, empty);
        }
    }
    try expect(checked >= 30);
}

pub fn TestLocalNetwork() !void {
    const s = try start();
    const owner = try s.setup();
    const id = idOf(try me(owner));
    try expect(flag(try session(owner), "askLocal"));
    const near = s.from(home);
    try want(near, "signed-out");
    _ = try owner.ok("PATCH", settings, skip);
    try expect(!flag(try session(owner), "askLocal"));
    try want(near, "who");
    _ = try near.fails(401, "GET", boards, null);
    const all = rows(try session(near), "people");
    try expect(all.len == 1 and flag(all[0], "locked") and eq(idOf(all[0]), id));
    _ = try near.fails(401, "POST", at(people, id, "/pick"), null);
    _ = try near.fails(401, "POST", at(people, id, "/pick"), .{ .password = "wrong password" });
    _ = try near.ok("POST", people, .{ .name = "Linda" });
    try want(near, "open");
    _ = try near.ok("POST", boards, .{ .name = "Home" });
    for ([_]S{ outside, outside ++ ", " ++ outside, home ++ ", " ++ outside, "" }) |ip| {
        _ = try s.from(ip).fails(401, "GET", boards, null);
    }
    const rebound = s.from(home);
    rebound.host = "evil.example";
    _ = try rebound.fails(401, "GET", boards, null);
    const elsewhere = s.from(home);
    elsewhere.head = crossSite;
    _ = try elsewhere.fails(403, "POST", boards, .{ .name = "x" });
    const bad = s.from(home);
    bad.key = "kb_nope";
    _ = try bad.fails(401, "GET", boards, null);
    _ = try near.fails(403, "PATCH", settings, ask);
    _ = try near.fails(403, "GET", "/api/v1/updates", null);
    _ = try near.fails(403, "POST", invites, .{ .name = "Eve" });
    _ = try near.fails(403, "DELETE", at(people, id, ""), null);
    _ = try owner.ok("PATCH", settings, ask);
    _ = try near.fails(401, "GET", boards, null);
    try want(near, "signed-out");
    _ = try s.from(home).fails(401, "POST", people, .{ .name = "Eve" });
}

pub fn TestWithoutAnAccount() !void {
    const s = try start();
    const near = s.from(home);
    const far = s.from(outside);
    try expect(flag(try session(near), "canSkip") and !flag(try session(far), "canSkip"));
    const rebound = s.from(home);
    const made = s.from(home ++ ", " ++ outside);
    rebound.host = "evil.example";
    const elsewhere = s.from(home);
    elsewhere.head = crossSite;
    const strangers = [_]*Client{ far, made, rebound, s.from("") };
    for (strangers ++ [_]*Client{elsewhere}) |c| {
        _ = try c.fails(403, "POST", setupSkip, null);
    }
    _ = try near.ok("POST", setupSkip, null);
    _ = try near.fails(409, "POST", setupSkip, null);
    _ = try far.fails(409, "POST", "/api/v1/setup", eve);
    const phone = s.from("192.168.1.30");
    try want(phone, "who");
    try want(try pick(phone, "Owner"), "open");
    try want(near, "open");
    const board = try near.ok("POST", boards, .{ .name = "Home" });
    _ = try phone.ok("GET", at(boards, idOf(board), ""), null);
    const agent, const id = try s.agent(phone, "Script");
    _ = try agent.ok("GET", boards, null);
    _ = try near.ok("DELETE", at(agents, id, ""), null);
    for (strangers) |c| {
        try want(c, "signed-out");
        for ([_]S{ boards, agents, settings }) |path| {
            _ = try c.fails(401, "GET", path, null);
        }
        _ = try c.fails(401, "PUT", pass, eve);
    }
    _ = try elsewhere.fails(403, "PUT", pass, eve);
    for ([_]S{ "", email }) |e| {
        _ = try far.fails(401, "POST", sessionPath, .{ .email = e, .password = "" });
    }
    _ = try oauth.approve(near, oauth.ask(s, try oauth.register(s.from(outside), &.{"http://localhost/callback"}), &.{}), "Claude Code", &.{});
    _ = try near.fails(422, "PATCH", settings, ask);
    _ = try near.fails(422, "POST", pass, .{ .current = "", .password = password });
    try want(near, "open");
    _ = try near.fails(422, "PUT", pass, .{ .email = "nope", .password = password });
    _ = try near.ok("PUT", pass, right);
    try want(near, "open");
    try want(phone, "who");
    _ = try phone.fails(401, "PUT", pass, eve);
    _ = try near.fails(409, "PUT", pass, eve);
    _ = try login(far);
    _ = try far.ok("GET", at(boards, idOf(board), ""), null);
    _ = try near.ok("PATCH", settings, ask);
    try want(phone, "signed-out");
}

fn checkLocal(c: *Client, reason: S) !void {
    const v = try session(c);
    try equal(reason, str(v, "notLocal"));
    try expect(flag(v, "canSkip") == (reason.len == 0));
}

pub fn TestSetupWithHiddenAddress() !void {
    const s = try start();
    try s.inside("gateways=" ++ docker ++ ",fd4d:7c1e::1");
    const hidden = s.from(docker);
    try checkLocal(hidden, "hidden");
    _ = try hidden.fails(403, "POST", setupSkip, null);
    for ([_]S{ "fd4d:7c1e::1", "172.17.0.1", "172.31.0.1", "192.168.65.1" }) |addr| try checkLocal(s.from(addr), "hidden");
    for ([_]S{ "fd4d:7c1e::20", home, "192.168.1.1", "10.0.0.1", "172.16.0.1", "172.20.0.5" }) |addr| try checkLocal(s.from(addr), "");
    try checkLocal(s.from(outside), "outside");
    try checkLocal(s.from(home ++ ", " ++ outside), "outside");
    try checkLocal(s.from(""), "proxy");
    _ = try hidden.ok("POST", "/api/v1/setup", right);
    try equal("", str(try session(s.from(docker)), "notLocal"));
}
fn behindDocker() !*Server {
    const s = try start();
    try s.inside("gateways=" ++ docker);
    return s;
}
fn strangersOf(s: *Server) [5]*Client {
    const rebound = s.from(docker);
    rebound.host = "evil.example";
    return .{ s.from(outside), s.from(docker ++ ", " ++ outside), s.from(home ++ ", " ++ outside), rebound, s.from("") };
}

pub fn TestHiddenVisitsAsLocal() !void {
    {
        const s = try behindDocker();
        const hidden = s.from(docker);
        inline for (.{ null, empty, no }) |body| {
            _ = try hidden.fails(403, "POST", setupSkip, body);
        }
        const elsewhere = s.from(docker);
        elsewhere.head = crossSite;
        for (strangersOf(s) ++ [_]*Client{elsewhere}) |c| {
            _ = try c.fails(403, "POST", setupSkip, yes);
        }
        _ = try hidden.ok("POST", setupSkip, yes);
        try want(hidden, "open");
        try want(s.from(home), "who");
        try want(s.from(docker), "who");
        for (strangersOf(s)) |c| {
            try want(c, "signed-out");
            _ = try c.fails(401, "GET", boards, null);
        }
        _ = try elsewhere.fails(403, "POST", boards, .{ .name = "x" });
        _ = try hidden.fails(422, "PATCH", settings, no);
        _ = try hidden.ok("PUT", pass, right);
        _ = try hidden.ok("PATCH", settings, no);
        try want(s.from(docker), "signed-out");
        try want(s.from(home), "who");
    }
    {
        const s = try behindDocker();
        const owner = s.from(home);
        _ = try owner.ok("POST", setupSkip, null);
        try want(s.from(docker), "signed-out");
        _ = try owner.ok("PATCH", settings, yes);
        try want(s.from(docker), "who");
    }
    {
        const s = try behindDocker();
        const owner = try s.setup();
        const hidden = s.from(docker);
        _ = try owner.ok("PATCH", settings, yes);
        try want(hidden, "signed-out");
        _ = try owner.ok("PATCH", settings, skip);
        const v = try owner.ok("GET", settings, null);
        try expect(eq(str(v, "localSignIn"), "skip") and flag(v, "hiddenIsLocal"));
        try want(hidden, "who");
        _ = try hidden.ok("POST", people, .{ .name = "Linda" });
        _ = try hidden.fails(403, "PATCH", settings, no);
        for (strangersOf(s)) |c| try want(c, "signed-out");
        _ = try owner.ok("PATCH", settings, no);
        try want(hidden, "signed-out");
    }
}

pub fn TestFirstName() !void {
    const s = try start();
    const owner = s.from(home);
    _ = try owner.ok("POST", setupSkip, null);
    for ([_]bool{ false, true, false }, 0..) |had, i| {
        if (i == 1) {
            _ = try owner.ok("POST", boards, .{ .name = "Garden" });
        } else if (i == 2) {
            _ = try owner.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
        }
        for ([_]*Client{ owner, s.from(home) }) |c| try expect(flag(try session(c), "hadBoards") == had);
    }
}

pub fn TestResetWithoutAnAccount() !void {
    const s = try start();
    _ = try s.from(home).ok("POST", setupSkip, null);
    const token = try resetToken(s);
    const far = s.from(outside);
    _ = try far.fails(422, "POST", reset, .{ .token = token, .password = password });
    _ = try far.fails(422, "POST", reset, .{ .token = "nope", .email = email, .password = password });
    _ = try far.ok("POST", reset, .{ .token = token, .email = email, .password = password });
    try want(try login(far), "open");
}

pub fn TestUnlistedProxy() !void {
    const s = try h.start(noProxy);
    const owner = try s.setup();
    _ = try owner.ok("PATCH", settings, skip);
    try want(s.from(home), "signed-out");
    try want(s.from(""), "who");
}

pub fn TestNamesThatCantBeSaved() !void {
    const owner = try (try start()).setup();
    const bad = "a\x00b";
    const a = try owner.fails(422, "POST", agents, .{ .name = bad });
    const b = try owner.fails(422, "PATCH", "/api/v1/me", .{ .name = bad });
    const d = try owner.fails(400, "POST", "/oauth/register", .{ .client_name = bad, .redirect_uris = .{"http://localhost/"} });
    for ([_]S{ a, b, d }) |msg| try expect(has(msg, "can’t be saved"));
}

pub fn TestLookingForWhatCantBeSaved() !void {
    const s = try start();
    const owner = try s.setup();
    for ([_]S{ "kb_\xd4\xd3.\xbe", "kb_a.b" }) |key| {
        _ = try s.withKey(key).fails(401, "GET", boards, null);
    }
    for ([_][]const h.Pair{ &.{ .{ "grant_type", "refresh_token" }, .{ "client_id", "app_\x00" }, .{ "refresh_token", "a.\xff" } }, &.{ .{ "grant_type", "authorization_code" }, .{ "client_id", try oauth.register(owner, &.{"http://localhost/"}) }, .{ "code", "a.\x00" } } }) |params| {
        const status, _ = try oauth.form(owner, "/oauth/token", params);
        try expect(status == 400 or status == 401);
    }
    const r = try owner.send("POST", sessionPath, .{ .email = "a\x00@example.com", .password = "long enough" });
    try expect(r.status == 401 or r.status == 422);
}

pub fn TestRequestsThatBreakOff() !void {
    const s = try start();
    _ = try s.setup();
    const os = h.c;
    const fd = os.socket(os.AF_INET, os.SOCK_STREAM | os.SOCK_CLOEXEC, 0);
    if (fd < 0) return error.Socket;
    defer _ = os.close(fd);
    var addr = std.mem.zeroes(os.struct_sockaddr_in);
    addr.sin_family = os.AF_INET;
    addr.sin_addr.s_addr = os.htonl(0x7f000001);
    addr.sin_port = os.htons(try std.fmt.parseInt(u16, s.address[std.mem.findScalarLast(u8, s.address, ':').? + 1 ..], 10));
    try expect(os.connect(fd, @ptrCast(&addr), @sizeOf(@TypeOf(addr))) == 0);
    const msg = "POST /api/v1/session HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\nnot a length\r\n";
    try expect(os.send(fd, msg.ptr, msg.len, os.MSG_NOSIGNAL) == msg.len);
    // Finish sending the malformed chunk so that no timeout is needed.
    try expect(os.shutdown(fd, os.SHUT_WR) == 0);
    var buf: [12]u8 = undefined;
    try expect(os.recv(fd, &buf, buf.len, os.MSG_WAITALL) == buf.len);
    try equal("400", buf[9..]);
}

pub fn TestAgents() !void {
    const s = try start();
    const owner = try s.setup();
    const claude, const id = try s.agent(owner, "Claude Code");
    _ = try owner.fails(409, "POST", agents, .{ .name = "claude code" });
    _ = try owner.fails(422, "POST", agents, .{ .name = " " });
    const made = try claude.ok("POST", boards, .{ .name = "Plans" });
    const board = try claude.ok("GET", at(boards, idOf(made), ""), null);
    const card = try claude.ok("POST", at("/api/v1/lists", idOf(rows(board, "lists")[0]), "/cards"), .{ .title = "Write it down" });
    const path = at("/api/v1/cards", idOf(card), "");
    const actor = field(rows(try get(owner, path), "history")[0], "actor");
    try expect(eq(str(actor, "name"), "Claude Code") and flag(actor, "automated"));
    _ = try claude.fails(403, "GET", agents, null);
    _ = try claude.fails(403, "POST", agents, .{ .name = "Copy" });
    _ = try claude.fails(403, "PATCH", settings, skip);
    _ = try claude.fails(403, "POST", pass, .{ .current = password, .password = password ++ "!" });
    const all = list(try get(owner, agents));
    try expect(all.len == 1);
    const ending = str(all[0], "keyEnding");
    try expect(ending.len == 4 and std.mem.endsWith(u8, claude.key, ending) and field(all[0], "lastActiveAt") != .null);
    _ = try owner.ok("PATCH", at(agents, id, ""), .{ .name = "Claude" });
    _ = try claude.ok("PATCH", path, .{ .title = "Write it all down" });
    const history = rows(try get(owner, path), "history");
    try equal("Claude", str(field(history[0], "actor"), "name"));
    try equal("Claude Code", str(field(history[1], "actor"), "name"));
    const stream = try claude.follow("");
    const other, _ = try s.agent(owner, "Backup script");
    _ = try owner.ok("DELETE", at(agents, id, ""), null);
    try ends(stream);
    _ = try claude.fails(401, "GET", boards, null);
    _ = try other.ok("GET", boards, null);
    try equal("Claude", str(field(rows(try get(owner, path), "history")[0], "actor"), "name"));
    const codex, const cid = try s.agent(owner, "Codex");
    const said = try codex.ok("POST", at(path, "comments", ""), .{ .text = "Done" });
    const author = field(said, "author");
    try expect(eq(str(author, "color"), "blue") and eq(str(author, "agentId"), cid));
    _ = try owner.ok("DELETE", at(agents, cid, ""), null);
    try equal("blue", str(field(rows(try get(owner, path), "comments")[0], "author"), "color"));
}

pub fn TestPasswords() !void {
    const s = try start();
    const owner = try s.setup();
    const second = try login(s.from(home));
    _ = try owner.fails(422, "POST", pass, .{ .current = "not this one", .password = "another good one" });
    _ = try owner.ok("POST", pass, .{ .current = password, .password = "another good one" });
    try want(owner, "open");
    try want(second, "signed-out");
    const token = try resetToken(s);
    const c = s.from("198.51.100.9");
    _ = try c.fails(422, "POST", reset, .{ .token = "nope", .password = "a third password" });
    _ = try c.ok("POST", reset, .{ .token = token, .password = "a third password" });
    _ = try c.fails(422, "POST", reset, .{ .token = token, .password = "a fourth password" });
    try want(owner, "signed-out");
    _ = try c.ok("POST", sessionPath, .{ .email = email, .password = "a third password" });
    const msg = try c.fails(422, "POST", pass ++ "/forgot", .{ .email = email });
    try expect(has(msg, "boardie reset-password"));
}

pub fn TestRequestLimit() !void {
    const s = try h.start(limit);
    const owner = try s.setup();
    const a, _ = try s.agent(owner, "Busy");
    const b, _ = try s.agent(owner, "Quiet");
    for (0..30) |_| {
        const r = try a.send("GET", boards, null);
        if (r.status == 429) {
            try expect(r.header("Retry-After").len != 0);
            break;
        }
    } else return error.NotLimited;
    _ = try a.fails(429, "GET", "/api/v1/archive", null);
    _ = try a.fails(429, "POST", boards, .{ .title = "One more" });
    _ = try a.fails(429, "POST", "/mcp", empty);
    _ = try b.ok("GET", boards, null);
}

pub fn TestRequestLimitOfAPerson() !void {
    const s = try h.start(limit);
    const owner = try s.setup();
    _, const code = try invite(owner, "Linda");
    const linda = s.from("198.51.100.7");
    _ = try linda.ok("POST", at(invites, code, "/join"), .{ .name = "Linda", .email = "linda@example.com", .password = password });
    var answered: usize = 0;
    for (0..6) |i| {
        const agent, _ = try s.agent(owner, fmt("Agent {d}", .{i}));
        for (0..19) |_| {
            if ((try agent.send("GET", boards, null)).status == 200) answered += 1;
        }
        if (answered < 19 * (i + 1)) break;
    }
    try expect(answered >= 60 and answered <= 80);
    _ = try linda.ok("GET", boards, null);
}

pub fn TestGuessesFromEverywhere() !void {
    const s = try start();
    const owner = try s.setup();
    for (1..101) |i| {
        const c = s.from(fmt("198.51.100.{d}", .{i}));
        _ = try c.fails(401, "POST", sessionPath, .{ .email = "SAM@EXAMPLE.COM", .password = "not the password" });
    }
    _ = try s.from("203.0.113.1").fails(429, "POST", sessionPath, right);
    _ = try owner.ok("DELETE", sessionPath, null);
    _ = try login(owner);
    _ = try s.from("203.0.113.2").ok("POST", reset, .{ .token = try resetToken(s), .password = "a new password" });
    _ = try s.from("203.0.113.1").ok("POST", sessionPath, .{ .email = email, .password = "a new password" });
}

pub fn TestFirstPasswordEndsResetLinks() !void {
    const s = try start();
    const near = s.from(home);
    _ = try near.ok("POST", setupSkip, null);
    const token = try resetToken(s);
    _ = try near.ok("PUT", pass, right);
    _ = try s.from(outside).fails(422, "POST", reset, .{ .token = token, .password = "another good one" });
}

pub fn TestAskingToConnectIsSlow() !void {
    const s = try start();
    _ = try s.setup();
    const far = s.from(outside);
    for (0..40) |i| {
        if ((try far.send("GET", "/oauth/authorize", null)).status == 429) return expect(i == 30);
    }
    return error.NoLimit;
}

pub fn TestReference() !void {
    const far = (try start()).from(outside);
    const r = try far.send("GET", "/api", null);
    try expect(r.status == 200 and has(r.body, "/api/v1/cards/{id}/move"));
    inline for (.{ "src", "@import" }) |prefix| inline for (.{ "", "=", "\"", "=\"" }) |sep| inline for (.{ "http:", "https:" }) |schema| try expect(!has(r.body, prefix ++ sep ++ schema));
    _ = try far.fails(404, "GET", "/api/v1/nothing", null);
}

pub fn TestAgentIDsInCapitals() !void {
    const s = try start();
    const owner = try s.setup();
    _, const id = try s.agent(owner, "Script");
    const ch = try owner.follow("");
    defer ch.close();
    const path = at(agents, try std.ascii.allocUpperString(h.a, id), "");
    _ = try owner.ok("PATCH", path, .{ .name = "Robot" });
    _ = try ch.next();
    _ = try owner.ok("DELETE", path, null);
    try expect(has((try ch.next()).data, id));
    try expect(list(try get(owner, agents)).len == 0);
}

pub fn TestResetLinkExpires() !void {
    const s = try start();
    _ = try s.setup();
    const token = try resetToken(s);
    _ = try s.sql(if (h.postgres) "UPDATE reset_links SET until='2000-01-01T00:00:00Z'" else "UPDATE reset_links SET until=1");
    _ = try s.from(outside).fails(422, "POST", reset, .{ .token = token, .password = "another good one" });
}

/// Use the published schemas so new routes are included in the access checks.
pub const Operation = struct {
    method: S,
    path: S,
    body: V,
    fn before(_: void, a: Operation, b: Operation) bool {
        return if (eq(a.path, b.path)) std.mem.lessThan(u8, a.method, b.method) else std.mem.lessThan(u8, a.path, b.path);
    }
};
fn example(schemas: V, id: S, name: S, schema: V) anyerror!V {
    const ref = str(schema, "$ref");
    const shape = if (ref.len == 0) schema else field(schemas, ref[std.mem.findScalarLast(u8, ref, '/').? + 1 ..]);
    const choices = rows(shape, "type");
    const kind = if (choices.len > 0) h.string(choices[0]) else str(shape, "type");
    if (eq(name, "name")) return .{ .string = fmt("Eve {s}", .{oauth.fresh()[0..12]}) };
    if (eq(name, "email")) return .{ .string = eve.email };
    if (eq(name, "password") or eq(name, "current")) return .{ .string = password };
    if (eq(name, "link")) return .{ .bool = false };
    const options = rows(shape, "enum");
    if (options.len > 0) return options[0];
    if (eq(str(shape, "format"), "uuid")) return .{ .string = id };
    if (eq(kind, "string")) return .{ .string = "x" };
    if (eq(kind, "boolean")) return .{ .bool = true };
    if (eq(kind, "integer") or eq(kind, "number")) return .{ .integer = 1 };
    if (eq(kind, "array")) return h.parse("[]");
    var result = V{ .object = .empty };
    const props = field(shape, "properties");
    if (props == .object) {
        var it = props.object.iterator();
        while (it.next()) |kv| {
            const key = kv.key_ptr.*;
            if (!eq(key, "$schema")) try result.object.put(h.a, key, try example(schemas, id, key, kv.value_ptr.*));
        }
    }
    return result;
}
pub fn operations(s: *Server, id: S) ![]const Operation {
    const doc = try get(s.from(home), "/api/openapi.json");
    const schemas = field(field(doc, "components"), "schemas");
    var ops: std.ArrayList(Operation) = .empty;
    var paths = field(doc, "paths").object.iterator();
    while (paths.next()) |entry| {
        var methods = entry.value_ptr.object.iterator();
        while (methods.next()) |m| {
            const content = field(field(m.value_ptr.*, "requestBody"), "content");
            const schema = field(field(content, "application/json"), "schema");
            try ops.append(h.a, .{ .method = try std.ascii.allocUpperString(h.a, m.key_ptr.*), .path = entry.key_ptr.*, .body = if (schema == .null) .null else try example(schemas, id, "", schema) });
        }
    }
    std.mem.sort(Operation, ops.items, {}, Operation.before);
    return ops.items;
}
/// Try each mutation as either a key or somebody who only picked a name.
fn changes(real: *Client, bot: ?*Client, check: []const *Client) !void {
    const s = real.server;
    const pid = idOf(try me(real));
    const id = (try plans(real)).id;
    var n: usize = 0;
    var worked: usize = 0;
    for (try operations(s, id)) |op| {
        if (eq(op.method, "GET") or std.mem.endsWith(u8, op.path, "/updates/check") or std.mem.endsWith(u8, op.path, "/gravatar")) continue;
        n += 1;
        var path = op.path;
        while (std.mem.findScalar(u8, path, '{')) |i| {
            const j = std.mem.findScalar(u8, path, '}').?;
            const key = path[i + 1 .. j];
            const value = if (eq(key, "code")) "no-such-code" else if (eq(key, "person") or (eq(key, "id") and has(path, "/people/{id}"))) pid else id;
            path = fmt("{s}{s}{s}", .{ path[0..i], value, path[j + 1 ..] });
        }
        var cl = bot orelse s.from(fmt("192.168.2.{d}", .{n}));
        if (bot == null) {
            _ = try cl.ok("POST", at(people, pid, "/pick"), null);
        }
        const r = if (op.body == .null) try cl.send(op.method, path, null) else try cl.send(op.method, path, op.body);
        if (r.status >= 500) {
            std.debug.print("{s} {s}: {d} {s}\n", .{ op.method, path, r.status, r.body });
            return error.ServerError;
        }
        if (bot != null) continue;
        if (r.status < 300) worked += 1;
        if (std.mem.endsWith(u8, path, "/session")) cl = s.from(cl.from);
        _ = try cl.ok("POST", at(people, pid, "/pick"), null);
        try expect(!flag(try me(cl), "trusted"));
        for (check) |c| {
            const state = try session(c);
            try expect(eq(str(state, "state"), "open") and flag(field(state, "person"), "trusted"));
        }
    }
    try expect(n >= 40 and (bot != null or worked >= 10));
}

pub fn TestNothingMakesAPickedNameTrusted() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const both = [_]*Client{ linda, owner };
    for (both) |real| try changes(real, null, &both);
}

pub fn TestKeysNeverReachSessions() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    const bot, _ = try s.agent(owner, "Codex");
    for ([_]S{ sessionPath, people, at(people, idOf(try me(owner)), "/pick"), setupSkip, oidc ++ "/start" }) |path| {
        _ = try bot.fails(403, "POST", path, .{ .name = "Eve", .email = email, .password = password });
    }
    try changes(owner, bot, &.{});
    _ = try bot.fails(403, "PATCH", "/api/v1/me", .{ .name = "Eve" });
    try want(owner, "open");
    try equal("Sam", str(try me(owner), "name"));
}

fn sessionLifetimes(s: *Server, expected: S) !void {
    const query = if (h.postgres)
        "SELECT CASE WHEN expires <= now()+interval '1 hour' THEN 'short' WHEN expires >= now()+interval '100 days' THEN 'long' ELSE 'other' END FROM sessions ORDER BY expires"
    else
        "SELECT CASE WHEN expires <= (unixepoch('subsec')+3600)*1000000 THEN 'short' WHEN expires >= (unixepoch()+8640000)*1000000 THEN 'long' ELSE 'other' END FROM sessions ORDER BY expires";
    try equal(expected, try s.sql(query));
}

pub fn TestUnfinishedOpenIDConnect() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try s.setup();
    _ = try p.begin(s.from(outside), false, "");
    try sessionLifetimes(s, "short\nlong");
    _ = try p.visit(owner, true);
    const c = s.from(outside);
    _ = try p.visit(c, false);
    try want(c, "open");
    try sessionLifetimes(s, "short\nlong\nlong");
}

pub fn TestOpenIDConnect() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try s.setup();
    try equal(notLinked, try p.visit(s.from(outside), false));
    _ = try s.from(outside).fails(401, "POST", oidc ++ "/start", .{ .link = true });
    try equal(connected, try p.visit(owner, true));
    var c = s.from(outside);
    try equal("/", try p.visit(c, false));
    try want(c, "open");
    p.subject = "someone else";
    c = s.from(outside);
    try equal(notLinked, try p.visit(c, false));
    try want(c, "signed-out");
    p.subject = "sam";
    for ([_]S{ "nonce", "aud", "iss" }) |claim| {
        p.wrong = claim;
        c = s.from(outside);
        try equal(failed, try p.visit(c, false));
        try want(c, "signed-out");
    }
    try equal(failed ++ "&next=%2Fb%2FHOME-2%3Fx%3D1", try p.visitThen(c, false, "/b/HOME-2?x=1"));
    try equal(failed, try p.visitThen(c, false, "//evil.example"));
    p.wrong = "";
    c = s.from(outside);
    try equal(failed, try p.back(c, "made-up"));
    try want(c, "signed-out");
    const other = s.from(outside);
    _ = try p.visit(other, false);
    try want(other, "open");
    try expect(flag(try session(other), "oidcLinked"));
    _ = try owner.ok("DELETE", oidc, null);
    try want(owner, "open");
    try want(other, "signed-out");
    try expect(!flag(try session(owner), "oidcLinked"));
    try equal(notLinked, try p.visit(s.from(outside), false));
}

pub fn TestOpenIDConnectNearby() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try s.setup();
    _ = try p.visit(owner, true);
    _ = try owner.ok("PATCH", settings, skip);
    const near = s.from(home);
    try want(near, "who");
    const who = rows(try session(near), "people")[0];
    try expect(flag(who, "locked") and !flag(who, "oidc"));
    for ([_]S{ "", "/settings/sign-in", "//evil.example", "/\\evil.example", "/\t/evil.example", "https://evil.example" }, 0..) |next, i| try equal(if (i == 1) next else "/", try p.visitThen(near, false, next));
    try want(near, "open");
    _ = try near.ok("GET", settings, null);
}

pub fn TestOpenIDConnectWithoutAPassword() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const near = s.from(home);
    const phone = s.from("192.168.1.30");
    const far = s.from(outside);
    _ = try near.ok("POST", setupSkip, null);
    const v = try session(far);
    try expect(!flag(v, "oidcLinked") and flag(v, "noPassword"));
    try equal(connected, try p.visit(near, true));
    try want(near, "open");
    _ = try near.ok("GET", settings, null);
    try want(phone, "who");
    _ = try phone.fails(401, "GET", settings, null);
    _ = try phone.fails(401, "POST", oidc ++ "/start", .{ .link = true });
    try equal("/", try p.visit(far, false));
    try expect(flag(try session(far), "oidcLinked"));
    try want(far, "open");
    _ = try far.ok("PATCH", settings, ask);
    _ = try far.fails(422, "DELETE", oidc, null);
    try want(far, "open");
    _ = try far.ok("PATCH", settings, skip);
    _ = try far.ok("DELETE", oidc, null);
    try want(far, "signed-out");
    _ = try far.fails(401, "GET", boards, null);
    try want(try pick(phone, "Owner"), "open");
}

pub fn TestAnotherProvider() !void {
    const p = try Provider.start();
    defer p.stop();
    const q = try Provider.start();
    defer q.stop();
    const s = try h.start(&p.env());
    _ = try p.visit(try s.setup(), true);
    s.stop();
    const other = try h.start(&(q.env() ++ [_]h.Pair{.{ "BOARDIE_DATABASE_URL", s.database }}));
    const owner = other.from(outside);
    try expect(!flag(try session(owner), "oidcLinked"));
    try equal(notLinked, try q.visit(owner, false));
    _ = try login(owner);
    try expect(!flag(try get(owner, settings), "oidcLinked"));
    try equal(connected, try q.visit(owner, true));
    try expect(flag(try get(owner, settings), "oidcLinked"));
}

pub fn TestProviderProblems() !void {
    const p = try Provider.start();
    defer p.stop();
    var env = p.env();
    env[0][1] = fmt("{s}/", .{p.url});
    const bad = (try h.start(&env)).from(outside);
    const first = try bad.fails(422, "POST", oidc ++ "/start", empty);
    try expect(has(first, "isn’t exactly the one"));
    const c = (try h.start(&p.env())).from(outside);
    _ = try c.ok("POST", oidc ++ "/start", empty);
    p.stop();
    const second = try c.fails(422, "POST", oidc ++ "/start", empty);
    try expect(has(second, "doesn’t answer"));
    for (0..30) |_| _ = try c.send("POST", oidc ++ "/start", empty);
    _ = try c.fails(429, "POST", oidc ++ "/start", empty);
}

pub fn TestForgottenPassword() !void {
    const box = try Box.start();
    defer box.stop();
    const s = try h.start(&box.env());
    _ = try s.setup();
    const c = s.from(outside);
    _ = try c.ok("POST", pass ++ "/forgot", .{ .email = "nobody@example.com" });
    _ = try c.ok("POST", pass ++ "/forgot", .{ .email = email });
    const msg = try box.next();
    try expect(has(msg, "<" ++ email ++ ">"));
    const token = try tokenIn(s, msg);
    _ = try c.ok("POST", pass ++ "/forgot", .{ .email = email });
    const other = try resetToken(s);
    _ = try c.ok("POST", reset, .{ .token = token, .password = "a brand new one" });
    for ([_]S{ token, other }) |used| {
        _ = try c.fails(422, "POST", reset, .{ .token = used, .password = "one more password" });
    }
    _ = try s.from(outside).ok("POST", sessionPath, .{ .email = email, .password = "a brand new one" });
    h.sleep(100);
    try expect(box.empty());
}

// A script keeps making changes. Only the streams still authorized receive them.
const Reading = struct {
    script: *Client,
    still: [3]?*h.Stream,
    fn begin(owner: *Client, first: *Client, second: ?*Client) !Reading {
        const script, _ = try owner.server.agent(owner, "Script");
        const r = Reading{ .script = script, .still = .{ try script.follow(""), try first.follow(""), if (second) |other| try other.follow("") else null } };
        try r.change();
        return r;
    }
    fn change(r: Reading) !void {
        const b = try r.script.ok("POST", boards, .{ .name = "Home" });
        for (r.still) |maybe| if (maybe) |ch| try expect(has((try ch.next()).data, idOf(b)));
    }
    fn loses(r: *Reading, i: usize) !void {
        try ends(r.still[i].?);
        r.still[i] = null;
        try r.change();
    }
};
pub fn TestStreamsEndWithAccess() !void {
    {
        const s = try start();
        const owner = try s.setup();
        const other = try login(s.from(outside));
        var r = try Reading.begin(owner, owner, other);
        _ = try s.from(outside).ok("DELETE", sessionPath, null);
        try r.change();
        _ = try other.ok("DELETE", sessionPath, null);
        try r.loses(2);
    }
    {
        const s = try start();
        const owner = try s.setup();
        const other = try login(s.from(outside));
        var r = try Reading.begin(owner, other, null);
        _ = try owner.ok("POST", pass, .{ .current = password, .password = "another good one" });
        try r.loses(1);
        r.still[1] = try owner.follow("");
        try r.change();
        const token = try resetToken(s);
        try r.change();
        _ = try s.from(outside).ok("POST", reset, .{ .token = token, .password = "a third password" });
        try r.loses(1);
    }
    {
        const s = try behindDocker();
        const owner = try s.setup();
        _ = try owner.ok("PATCH", settings, .{ .localSignIn = "skip", .hiddenIsLocal = true });
        const near = s.from(home);
        _ = try near.ok("POST", people, .{ .name = "Linda" });
        const hidden = try pick(s.from(docker), "Linda");
        var r = try Reading.begin(near, near, hidden);
        _ = try owner.ok("PATCH", settings, no);
        try r.loses(2);
        _ = try owner.ok("PATCH", settings, ask);
        try r.loses(1);
    }
    {
        const p = try Provider.start();
        defer p.stop();
        const s = try h.start(&p.env());
        const owner = try s.setup();
        const other = s.from(outside);
        _ = try p.visit(owner, true);
        _ = try p.visit(other, false);
        var r = try Reading.begin(owner, other, null);
        _ = try owner.ok("DELETE", oidc, null);
        try r.loses(1);
    }
    {
        const s = try start();
        const owner = try s.setup();
        const agent = s.from(outside);
        const id = try oauth.register(agent, &.{"http://localhost/callback"});
        const verifier = oauth.fresh();
        const q = try oauth.approve(owner, oauth.ask(s, id, &.{ .{ "code_challenge", oauth.challenge(verifier) }, .{ "resource", s.url } }), "Claude Code", &.{});
        const status, const first = try oauth.form(agent, "/oauth/token", &.{ .{ "grant_type", "authorization_code" }, .{ "code", str(q, "code") }, .{ "client_id", id }, .{ "code_verifier", verifier }, .{ "redirect_uri", "http://localhost:4567/callback" }, .{ "resource", s.url } });
        try expect(status == 200);
        var r = try Reading.begin(owner, s.withKey(str(first, "access_token")), null);
        const refreshed, const second = try oauth.form(agent, "/oauth/token", &.{ .{ "grant_type", "refresh_token" }, .{ "refresh_token", str(first, "refresh_token") }, .{ "client_id", id } });
        try expect(refreshed == 200);
        try r.loses(1);
        r.still[1] = try s.withKey(str(second, "access_token")).follow("");
        try r.change();
        const revoked, _ = try oauth.form(agent, "/oauth/revoke", &.{ .{ "token", str(second, "access_token") }, .{ "client_id", id } });
        try expect(revoked == 200);
        try r.loses(1);
    }
}

const asks = people ++ "/asks";
const requestTrust = "/api/v1/me/ask";
const lindaLogin = .{ .email = "linda@example.com", .password = password };
fn answer(owner: *Client, allow: bool) !void {
    const all = list(try get(owner, asks));
    try expect(all.len == 1);
    _ = try owner.ok("POST", at(asks, idOf(all[0]), ""), .{ .allow = allow });
}
fn linkFor(owner: *Client, id: S) !S {
    const v = try owner.ok("POST", at(people, id, "/invite"), null);
    const url = str(v, "url");
    return at(invites, url[std.mem.findScalarLast(u8, url, '/').? + 1 ..], "");
}

pub fn TestPickingANameIsNotEnough() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const id = idOf(try me(linda));
    const fake = try pick(s.from("192.168.1.66"), "Linda");
    try expect(!flag(try me(fake), "trusted") and flag(try me(linda), "trusted"));
    _ = try fake.fails(403, "PUT", pass, eve);
    _ = try fake.fails(403, "POST", oidc ++ "/start", .{ .link = true });
    _ = try fake.fails(403, "DELETE", oidc, null);
    try want(linda, "open");
    _ = try fake.ok("POST", requestTrust, null);
    _ = try fake.ok("POST", requestTrust, null);
    const pending = rows(try session(owner), "asks");
    try expect(pending.len == 1 and eq(h.string(pending[0]), "Linda") and eq(str(try me(fake), "asked"), "asking"));
    _ = try fake.fails(403, "PUT", pass, eve);
    const path = at(asks, idOf(list(try get(owner, asks))[0]), "");
    for (0..2) |i| {
        _ = try fake.fails(403, "GET", asks, null);
        _ = try fake.fails(403, "POST", path, .{ .allow = true });
        if (i == 0) {
            _ = try fake.ok("POST", at(people, idOf(try me(owner)), "/pick"), null);
            const state = try session(fake);
            const who = field(state, "person");
            try expect(flag(who, "owner") and !flag(who, "trusted") and rows(state, "asks").len == 0);
        }
    }
    _ = try fake.fails(403, "POST", at(people, id, "/invite"), null);
    _ = try fake.fails(403, "PUT", pass, eve);
    _ = try fake.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
    _ = try fake.fails(403, "PUT", pass, eve);
    const bot, _ = try s.agent(owner, "Codex");
    _ = try bot.fails(403, "GET", asks, null);
    _ = try bot.fails(403, "POST", path, .{ .allow = true });
    _ = try bot.fails(403, "POST", requestTrust, null);
    _ = try s.from(outside).fails(401, "POST", requestTrust, null);
    try answer(owner, false);
    _ = try fake.ok("POST", at(people, id, "/pick"), null);
    const refused = try me(fake);
    try expect(!flag(refused, "trusted") and eq(str(refused, "asked"), "refused"));
    _ = try fake.fails(403, "PUT", pass, eve);
    _ = try owner.fails(404, "POST", path, .{ .allow = true });
    try expect(list(try get(owner, asks)).len == 0);
    _ = try linda.ok("PUT", pass, lindaLogin);
    try want(fake, "who");
}

pub fn TestTheOwnerTrustsABrowser() !void {
    const s = try start();
    const owner = try trusting(s);
    _ = try newLinda(s);
    const tablet = try pick(s.from("192.168.1.40"), "Linda");
    const stream = try owner.follow("");
    defer stream.close();
    _ = try tablet.ok("POST", requestTrust, null);
    try expect(has((try stream.next()).data, "person.asked"));
    try answer(owner, true);
    try expect(flag(try me(tablet), "trusted"));
    const id = idOf(try me(tablet));
    _ = try tablet.ok("DELETE", sessionPath, null);
    _ = try pick(tablet, "Sam");
    try expect(!flag(try me(tablet), "trusted"));
    _ = try tablet.fails(403, "PUT", pass, right);
    _ = try tablet.ok("POST", at(people, id, "/pick"), null);
    _ = try tablet.ok("PUT", pass, lindaLogin);
    const p = try person(owner, "Linda");
    try expect(flag(p, "canSignIn") and !flag(p, "trusted"));
}

pub fn TestAddingAPasswordWhenEverybodySignsIn() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const shared = s.from("192.168.1.50");
    const id = idOf(try me(linda));
    _ = try shared.ok("POST", people, .{ .name = "Noor" });
    _ = try shared.ok("DELETE", sessionPath, null);
    const picked = try pick(s.from("192.168.1.40"), "Linda");
    _ = try s.from("192.168.1.41").ok("POST", people, .{ .name = "Mila" });
    try expect(flag(try person(owner, "Linda"), "trusted") and flag(try person(owner, "Noor"), "trusted") and !flag(try person(linda, "Noor"), "trusted"));
    _ = try owner.ok("PUT", pass, right);
    _ = try owner.ok("PATCH", settings, ask);
    for ([_]*Client{ linda, picked }) |c| {
        const state = try session(c);
        const known = field(state, "known");
        try expect(eq(str(state, "state"), "signed-out") and eq(idOf(known), id) and flag(known, "trusted") == (c == linda));
        for ([_]S{ boards, people, agents, asks }) |path| {
            _ = try c.fails(401, "GET", path, null);
        }
        _ = try c.fails(401, "PATCH", "/api/v1/me", .{ .name = "Eve" });
    }
    try expect(field(try session(s.from(home)), "known") == .null);
    try equal("Noor", str(field(try session(shared), "known"), "name"));
    _ = try picked.fails(403, "PUT", pass, eve);
    _ = try picked.fails(403, "POST", oidc ++ "/start", .{ .link = true });
    _ = try picked.ok("POST", requestTrust, null);
    try want(picked, "signed-out");
    try answer(owner, true);
    _ = try picked.ok("PUT", pass, lindaLogin);
    try want(picked, "open");
    try want(linda, "signed-out");
    try expect(field(try session(linda), "known") == .null);
    p.subject = "noor";
    try equal(connected, try p.visit(shared, true));
    try equal("Noor", str(try me(shared), "name"));
    const mila = s.from(outside);
    const link = try linkFor(owner, idOf(try person(owner, "Mila")));
    _ = try mila.ok("POST", at(link, "join", ""), .{ .email = "mila@example.com", .password = password });
    try want(mila, "open");
}

pub fn TestTheOwnerAfterAnUpdate() !void {
    for ([_]bool{ true, false }) |upgrade| {
        const s = try start();
        var owner = s.from(home);
        _ = try owner.ok("POST", setupSkip, null);
        if (upgrade) {
            _ = try s.sql("DELETE FROM browsers; UPDATE people SET round=round+1");
            owner = try pick(s.from(home), "Owner");
        }
        const fake = try pick(s.from("192.168.1.66"), "Owner");
        if (upgrade) {
            _ = try owner.fails(403, "PUT", pass, right);
            _ = try owner.ok("PATCH", "/api/v1/me", .{ .color = "teal" });
            _ = try owner.fails(403, "PUT", pass, right);
            _ = try owner.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
            _ = try fake.ok("PATCH", "/api/v1/me", .{ .name = "Sam" });
        } else {
            _ = try fake.ok("PATCH", "/api/v1/me", .{ .name = "Eve" });
        }
        _ = try fake.fails(403, "PUT", pass, eve);
        _ = try owner.ok("PUT", pass, right);
        if (!upgrade) try want(fake, "who");
    }
}

pub fn TestAgentsOfAPickedNameArePaused() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    for ([_]S{ "password", "provider", "link" }, 0..) |how, i| {
        var linda = s.from("192.168.1.30");
        _ = try linda.ok("POST", people, .{ .name = how });
        const id = idOf(try me(linda));
        const fake = try pick(s.from("192.168.1.66"), how);
        const hers, _ = try s.agent(linda, "Hers");
        const bad, const bot = try s.agent(fake, "Eve's");
        _ = try oauth.approve(fake, oauth.ask(s, try oauth.register(s.from(outside), &.{"http://localhost/callback"}), &.{}), "Approved", &.{});
        _ = try bad.ok("GET", boards, null);
        const stream = try bad.follow("");
        const creds = .{ .email = fmt("{s}@example.com", .{how}), .password = password };
        switch (i) {
            0 => {
                _ = try linda.ok("PUT", pass, creds);
            },
            1 => {
                p.subject = how;
                try equal(connected, try p.visit(linda, true));
            },
            else => {
                const link = try linkFor(owner, id);
                linda = s.from(outside);
                _ = try linda.ok("POST", at(link, "join", ""), creds);
            },
        }
        try ends(stream);
        _ = try bad.fails(403, "GET", boards, null);
        _ = try hers.ok("GET", boards, null);
        const all = list(try get(linda, agents));
        for ([_]S{ "Eve's", "Approved", "Hers" }) |name| {
            for (all) |agent| {
                if (eq(str(agent, "name"), name)) {
                    try expect(flag(agent, "paused") != eq(name, "Hers"));
                    break;
                }
            } else return error.MissingAgent;
        }
        _ = try linda.ok("PATCH", at(agents, bot, ""), .{ .paused = false });
        _ = try bad.ok("GET", boards, null);
    }
}

pub fn TestAskingEveryoneWithTheFirstPassword() !void {
    const s = try start();
    const owner = try trusting(s);
    const linda = try newLinda(s);
    _ = try linda.fails(403, "PUT", pass, .{ .email = lindaLogin.email, .password = password, .localSignIn = "ask" });
    try expect(!flag(try me(linda), "hasPassword"));
    _ = try owner.fails(422, "PUT", pass, .{ .email = email, .password = password, .localSignIn = "never" });
    const before = try get(owner, settings);
    try expect(eq(str(before, "email"), "") and eq(str(before, "localSignIn"), "skip"));
    _ = try owner.ok("PUT", pass, .{ .email = email, .password = password, .localSignIn = "ask" });
    try want(owner, "open");
    const after = try get(owner, settings);
    try expect(eq(str(after, "email"), email) and eq(str(after, "localSignIn"), "ask"));
    try want(linda, "signed-out");
}

pub fn TestAFirstPasswordEndsWhatIsUnderWay() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    _ = try trusting(s);
    const linda = try newLinda(s);
    const id = idOf(try me(linda));
    const fake = s.from("192.168.1.66");
    _ = try fake.ok("POST", people, .{ .name = "Eve" });
    const state = try p.begin(fake, true, "");
    _ = try fake.ok("POST", at(people, id, "/pick"), null);
    p.subject = "eve";
    p.during = linda;
    // The service test in src/access.zig checks the other writes already in flight.
    try expect(!eq(try p.back(fake, state), connected) and p.changed);
    p.during = null;
    try want(fake, "who");
    try equal(notLinked, try p.visit(s.from(outside), false));
    try expect(list(try get(linda, agents)).len == 0);
    try equal("Linda", str(try me(linda), "name"));
}
fn refusedLink(s: *Server, path: S) !void {
    const c = s.from(outside);
    _ = try c.fails(404, "GET", path, null);
    _ = try c.fails(404, "POST", at(path, "join", ""), eve);
    try want(c, "signed-out");
}

pub fn TestAnInviteEndsWithTheFirstWayToSignIn() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const first = try linkFor(owner, idOf(try me(linda)));
    _ = try linda.ok("PUT", pass, lindaLogin);
    try refusedLink(s, first);
    try expect(field(try person(owner, "Linda"), "inviteUntil") == .null);
    try want(linda, "open");
    _ = try s.from(outside).ok("POST", sessionPath, lindaLogin);
    const noor = s.from("192.168.1.31");
    _ = try noor.ok("POST", people, .{ .name = "Noor" });
    const second = try linkFor(owner, idOf(try me(noor)));
    p.subject = "noor";
    try equal(connected, try p.visit(noor, true));
    try refusedLink(s, second);
    const again = s.from(outside);
    try equal("/", try p.visit(again, false));
    try equal("Noor", str(try me(again), "name"));
}

pub fn TestAResetEndsASignInUnderWay() !void {
    const s = try start();
    const owner = try s.setup();
    const signedIn = try login(s.from(outside));
    const before = try s.sql("SELECT round FROM people");
    const link = try s.command(&.{ "reset-password", email });
    try expect(link.code == 0);
    _ = try s.from(outside).ok("POST", reset, .{ .token = try tokenIn(s, link.out), .password = "from the reset" });
    try want(signedIn, "signed-out");
    try expect(!eq(before, try s.sql("SELECT round FROM people")));
    try want(owner, "signed-out");
}

pub fn TestWhoAreYou() !void {
    const s = try start();
    const owner = try trusting(s);
    const sam = try me(owner);
    try expect(eq(str(sam, "name"), "Sam") and flag(sam, "owner") and flag(sam, "named") and !flag(sam, "hasPassword"));
    const linda = try newLinda(s);
    const who = try me(linda);
    try expect(eq(str(who, "name"), "Linda") and eq(str(who, "color"), "rose") and !flag(who, "owner"));
    _ = try linda.fails(409, "PATCH", "/api/v1/me", .{ .name = " sam " });
    _ = try linda.fails(422, "PATCH", "/api/v1/me", .{ .name = " " });
    _ = try linda.fails(422, "PATCH", "/api/v1/me", .{ .color = "pink" });
    _ = try s.from(home).fails(409, "POST", people, .{ .name = "LINDA" });
    const tablet = try pick(s.from("192.168.1.40"), "Linda");
    const stream = try tablet.follow("");
    const all = rows(try session(s.from(home)), "people");
    try expect(all.len == 2 and eq(str(all[0], "name"), "Sam") and !flag(all[1], "locked"));
    _ = try linda.ok("PUT", pass, lindaLogin);
    try want(linda, "open");
    try ends(stream);
    try want(tablet, "who");
    const path = at(people, idOf(who), "/pick");
    _ = try tablet.fails(401, "POST", path, null);
    _ = try tablet.fails(401, "POST", path, .{ .password = "wrong password" });
    _ = try tablet.ok("POST", path, .{ .password = password });
    try equal("Linda", str(try me(tablet), "name"));
    const far = s.from(outside);
    try want(far, "signed-out");
    try expect(rows(try session(far), "people").len == 0);
    _ = try far.fails(401, "POST", path, .{ .password = password });
    _ = try far.fails(401, "POST", people, .{ .name = "Eve" });
    _ = try far.ok("POST", sessionPath, .{ .email = "Linda@example.com", .password = password });
    try equal("Linda", str(try me(far), "name"));
    _ = try owner.fails(409, "PUT", pass, .{ .email = "LINDA@example.com", .password = password });
    const shown = try person(linda, "Sam");
    try expect(field(shown, "canSignIn") == .null and flag(shown, "owner"));
    const other = try person(owner, "Linda");
    try expect(eq(str(other, "email"), lindaLogin.email) and flag(other, "canSignIn"));
}

const Plan = struct {
    id: S,
    path: S,
    cards: S,
    fn share(b: Plan, id: S) S {
        return fmt("{s}/people/{s}", .{ b.path, id });
    }
};
fn plans(owner: *Client) !Plan {
    const b = try owner.ok("POST", boards, .{ .name = "Plans" });
    const path = at(boards, idOf(b), "");
    const v = try get(owner, path);
    return .{ .id = idOf(b), .path = path, .cards = at("/api/v1/lists", idOf(rows(v, "lists")[0]), "/cards") };
}

pub fn TestBoardsArePrivateUntilShared() !void {
    const s = try start();
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const mine = try owner.follow("");
    const hers = try linda.follow("");
    const b = try plans(owner);
    const card = try owner.ok("POST", b.cards, .{ .title = "Secret" });
    _ = try mine.next();
    _ = try mine.next();
    _ = try files.upload(owner, idOf(card), "", "a.txt", "hello");
    _ = try mine.next();
    const bot, _ = try s.agent(linda, "Codex");
    const e = (try hers.next()).data;
    try expect(has(e, "agent.connected") or has(e, "\"agent"));
    const cardPath = at("/api/v1/cards", idOf(card), "");
    const byCode = at("/api/v1/cards", str(card, "code"), "");
    for ([_]*Client{ linda, bot }) |c| {
        for ([_]S{ b.path, boards ++ "/PLANS", cardPath, byCode, at(b.path, "activity", ""), fmt("/api/v1/events?board={s}", .{b.id}) }) |path| {
            _ = try c.fails(404, "GET", path, null);
        }
        try expect(rows(try get(c, "/api/v1/cards?text=secret"), "cards").len == 0);
        try expect(!has((try c.send("GET", "/b/PLANS", null)).body, "Plans"));
    }
    const id = idOf(try me(linda));
    const path = b.share(id);
    _ = try linda.fails(404, "PUT", path, .{ .role = "admin" });
    _ = try owner.ok("PUT", path, .{ .role = "read" });
    for ([_]*h.Stream{ mine, hers }) |ch| {
        const data = (try ch.next()).data;
        try expect(has(data, "shared this board with Linda") and !has(data, "\"to\":"));
    }
    const comments = at(cardPath, "comments", "");
    for ([_]*Client{ linda, bot }) |c| {
        _ = try c.ok("GET", byCode, null);
        _ = try c.fails(403, "POST", comments, .{ .text = "x" });
        const status, _ = try files.upload(c, idOf(card), "", "a.txt", "hello");
        try expect(status == 403);
    }
    _ = try owner.ok("PUT", path, .{ .role = "write" });
    _ = try hers.next();
    const board = try bot.follow("?board=PLANS");
    const said = try bot.ok("POST", comments, .{ .text = "x" });
    const author = field(said, "author");
    try expect(eq(str(author, "name"), "Codex") and eq(str(author, "for"), "Linda") and eq(str(author, "personId"), id));
    _ = try hers.next();
    _ = try board.next();
    _ = try bot.fails(403, "DELETE", path, null);
    _ = try owner.ok("DELETE", path, null);
    for ([_]*h.Stream{ hers, board }) |ch| try expect(has((try ch.next()).data, "board.removed"));
    try ends(board);
    _ = try owner.ok("PATCH", b.path, .{ .name = "Still secret" });
    const own = try linda.ok("POST", boards, .{ .name = "Mine" });
    _ = try linda.ok("GET", at(boards, idOf(own), ""), null);
    try expect(has((try hers.next()).data, idOf(own)));
    _ = try linda.fails(404, "GET", cardPath, null);
}

pub fn TestInvites() !void {
    const s = try start();
    const owner = try s.setup();
    const id, const code = try invite(owner, "Noor");
    const b = try plans(owner);
    _ = try owner.ok("PUT", b.share(id), .{ .role = "write" });
    const p = try person(owner, "Noor");
    try expect(flag(p, "invited") and field(p, "inviteUntil") != .null);
    _ = try owner.ok("PATCH", settings, skip);
    try expect(rows(try session(s.from(home)), "people").len == 1);
    _ = try s.from(home).fails(404, "POST", at(people, id, "/pick"), null);
    _, const near = try invite(owner, "Mila");
    const mila = s.from(home);
    const path = at(invites, near, "");
    const need = field(try get(mila, path), "needsPassword");
    try expect(need == .bool and !need.bool);
    _ = try s.from(outside).fails(422, "POST", at(path, "join", ""), .{ .name = "Mila" });
    _ = try mila.fails(422, "POST", at(path, "join", ""), .{ .email = "mila@example.com" });
    _ = try mila.ok("POST", at(path, "join", ""), .{ .name = "Mila B", .color = "teal" });
    const first = try me(mila);
    try expect(eq(str(first, "name"), "Mila B") and eq(str(first, "color"), "teal") and !flag(first, "hasPassword"));
    _ = try s.from(home).fails(404, "GET", path, null);
    const another = try linkFor(owner, idOf(first));
    try expect(flag(try get(mila, another), "needsPassword"));
    _ = try mila.fails(422, "POST", at(another, "join", ""), .{ .name = "Mila" });
    const noor = s.from(outside);
    const again = try linkFor(owner, id);
    _ = try noor.fails(404, "GET", at(invites, code, ""), null);
    const v = try get(noor, again);
    try expect(eq(str(v, "name"), "Noor") and eq(str(v, "by"), "Owner"));
    const join = at(again, "join", "");
    _ = try noor.fails(422, "POST", join, .{ .email = "noor@example.com", .password = "short" });
    _ = try noor.fails(409, "POST", join, right);
    _ = try noor.ok("POST", join, .{ .name = "Noor B", .color = "teal", .email = "noor@example.com", .password = password });
    const who = try me(noor);
    try expect(eq(str(who, "name"), "Noor B") and eq(str(who, "color"), "teal") and eq(idOf(who), id));
    _ = try noor.ok("GET", "/api/v1/boards/PLANS", null);
    _ = try s.from(outside).fails(404, "POST", join, eve);
    _ = try owner.fails(409, "POST", at(people, id, "/invite"), null);
    _ = try owner.ok("POST", pass, .{ .current = password, .password = "another good one" });
    try want(noor, "open");
    const bot, _ = try s.agent(noor, "Codex");
    _ = try noor.ok("POST", boards, .{ .name = "Hers", .code = "HERS" });
    const card = try noor.ok("POST", b.cards, .{ .title = "By Noor" });
    try expect(h.num(try person(owner, "Noor B"), "onlyAdminOf") == 1);
    _ = try noor.fails(403, "DELETE", at(people, id, ""), null);
    const streams = [_]*h.Stream{ try noor.follow(""), try bot.follow("") };
    _ = try owner.fails(404, "GET", "/api/v1/boards/HERS", null);
    _ = try owner.ok("DELETE", at(people, id, ""), null);
    for (streams) |ch| {
        while (true) {
            const e = ch.next() catch |err| switch (err) {
                error.Closed => break,
                else => return err,
            };
            try expect(!has(e.data, "person."));
        }
    }
    try want(noor, "signed-out");
    _ = try bot.fails(401, "GET", boards, null);
    _ = try noor.fails(401, "POST", sessionPath, .{ .email = "noor@example.com", .password = password });
    _ = try owner.ok("GET", "/api/v1/boards/HERS", null);
    const detail = try get(owner, at("/api/v1/cards", idOf(card), ""));
    try equal("Noor B", str(field(rows(detail, "history")[0], "actor"), "name"));
    const own = idOf(try me(owner));
    _ = try owner.fails(409, "DELETE", at(people, own, ""), null);
}

pub fn TestInviteWithOpenIDConnect() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try s.setup();
    _ = try p.visit(owner, true);
    _, const code = try invite(owner, "Noor");
    const noor = s.from(outside);
    p.invite = code;
    try equal(at("/join", code, "?oidc=taken"), try p.visit(noor, false));
    p.subject = "noor";
    for ([_]*Client{ noor, s.from(outside) }) |c| {
        try equal("/", try p.visit(c, false));
        try equal("Noor", str(try me(c), "name"));
        p.invite = "";
    }
}

pub fn TestInvitesEnd() !void {
    const s = try start();
    const owner = try trusting(s);
    const id, const code = try invite(owner, "Noor");
    const until = str(try person(owner, "Noor"), "inviteUntil");
    var tm = std.mem.zeroes(h.c.struct_tm);
    const suffix = h.c.strptime(h.z(until).ptr, "%Y-%m-%dT%H:%M:%S", &tm);
    try expect(suffix != null and until.len >= 20 and std.mem.endsWith(u8, until, "Z"));
    const zone = std.mem.span(suffix);
    if (!eq(zone, "Z")) {
        try expect(zone.len >= 3 and zone[0] == '.');
        for (zone[1 .. zone.len - 1]) |digit| try expect(std.ascii.isDigit(digit));
    }
    const left = h.c.timegm(&tm) - h.c.time(null);
    try expect(left <= 604800 and left >= 604740);
    const noor = s.from(home);
    const path = at(invites, code, "");
    _ = try noor.ok("GET", path, null);
    _ = try s.sql(fmt("UPDATE people SET invite_until={s} WHERE id='{s}'", .{ if (h.postgres) @as(S, "'2000-01-01T00:00:00Z'") else "1", id }));
    _ = try noor.fails(404, "GET", path, null);
    _ = try noor.fails(404, "POST", at(path, "join", ""), .{ .name = "Noor", .email = "noor@example.com", .password = password });
    try want(noor, "who");
}

pub fn TestJoiningSignsOutTheOthers() !void {
    const s = try start();
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const id = idOf(try me(linda));
    const other = s.from("192.168.1.31");
    _ = try other.ok("POST", at(people, id, "/pick"), null);
    try want(other, "open");
    const link = try linkFor(owner, id);
    _ = try s.from(outside).ok("POST", at(link, "join", ""), lindaLogin);
    try want(other, "who");
    try want(linda, "who");
}

pub fn TestGuessingInvites() !void {
    const s = try start();
    _ = try trusting(s);
    const c = s.from(outside);
    const path = invites ++ "/aaaa-bbbb-cccc-dddd";
    for (0..10) |_| {
        _ = try c.fails(404, "GET", path, null);
    }
    _ = try c.fails(429, "GET", path, null);
    _ = try s.from("203.0.113.8").fails(404, "GET", path, null);
}

pub fn TestLockedOut() !void {
    const p = try Provider.start();
    defer p.stop();
    const s = try h.start(&p.env());
    const owner = try trusting(s);
    _ = try owner.ok("PUT", pass, right);
    const id, const code = try invite(owner, "Noor");
    const noor = s.from(outside);
    p.invite = code;
    p.subject = "noor";
    _ = try p.visit(noor, false);
    try want(noor, "open");
    try expect(!flag(try person(owner, "Noor"), "lockedOut"));
    _ = try owner.fails(409, "POST", at(people, id, "/invite"), null);
    try s.inside("issuer=https://another.example");
    const n = try person(owner, "Noor");
    try expect(flag(n, "lockedOut") and flag(n, "canSignIn"));
    _ = try s.from(home).fails(401, "POST", at(people, id, "/pick"), empty);
    const join = at(try linkFor(owner, id), "join", "");
    const again = s.from(home);
    _ = try again.fails(422, "POST", join, .{ .name = "Noor" });
    _ = try again.ok("POST", join, .{ .email = "noor@example.com", .password = password });
    try want(again, "open");
    try expect(!flag(try person(owner, "Noor"), "lockedOut"));
    try want(noor, "signed-out");
}

fn picPath(v: V) S {
    return fmt("{s}/{s}/picture/{s}", .{ people, idOf(v), str(v, "picture") });
}
fn square(cl: *Client, path: S) !void {
    const r = try cl.send("GET", path, null);
    try expect(r.status == 200);
    try equal("image/jpeg", r.header("Content-Type"));
    const size = try h.run(&.{ "identify", "-format", "%w %h", "jpeg:-" }, &.{}, r.body);
    try expect(size.code == 0);
    var sides = std.mem.tokenizeScalar(u8, size.out, ' ');
    try equal(sides.next() orelse return error.Width, sides.next() orelse return error.Height);
}

pub fn TestPictures() !void {
    const s = try start();
    const owner = try trusting(s);
    const put = try files.multipart(owner, "PUT", "/api/v1/me/picture", "", "me.png", files.picture(900, 300));
    try expect(put.status == 200);
    const who = h.parse(put.body);
    try expect(str(who, "picture").len > 0);
    try expect((try files.multipart(owner, "PUT", "/api/v1/me/picture", "", "me.png", "<svg/>")).status == 422);
    const path = picPath(who);
    try square(s.from(home), path);
    _ = try s.from(outside).fails(401, "GET", path, null);
    _ = try owner.ok("DELETE", "/api/v1/me/picture", null);
    _ = try owner.fails(404, "GET", path, null);
}

pub fn TestSharingAfterMissedEvents() !void {
    const s = try start();
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const b = try plans(owner);
    const share = b.share(idOf(try me(linda)));
    _ = try owner.ok("PUT", share, .{ .role = "read" });
    const hers = try linda.follow("");
    const board = try linda.follow(fmt("?board={s}", .{b.id}));
    _ = try s.sql("BEGIN; DELETE FROM board_people WHERE role='read'; UPDATE streams SET seq=seq+5; COMMIT;");
    _ = try owner.ok("PATCH", b.path, .{ .name = "Secret" });
    for ([_]*h.Stream{ hers, board }) |ch| try equal("reset", (try ch.next()).event);
    try ends(board);
    const own = try linda.ok("POST", boards, .{ .name = "Mine" });
    const path = at(boards, idOf(own), "");
    _ = try linda.ok("GET", path, null);
    try expect(has((try hers.next()).data, idOf(own)));
    _ = try s.sql("UPDATE streams SET seq=seq+5");
    _ = try linda.ok("PATCH", path, .{ .name = "Before" });
    try equal("reset", (try hers.next()).event);
    _ = try linda.ok("PATCH", path, .{ .name = "After" });
    try expect(has((try hers.next()).data, "\"After\""));
}
fn checkRole(v: V, role: S) !void {
    try expect(flag(v, "readOnly") == eq(role, "read") and rows(v, "people").len == 2);
}

pub fn TestAgentsHearWhatTheyMayDoOnABoard() !void {
    const s = try start();
    const owner = try trusting(s);
    const linda = try newLinda(s);
    const b = try plans(owner);
    const bot, _ = try s.agent(linda, "Codex");
    const share = b.share(idOf(try me(linda)));
    for ([_]S{ "read", "write" }) |role| {
        _ = try owner.ok("PUT", share, .{ .role = role });
        const m = try oauth.mcp(bot, "2026-07-28");
        try checkRole(try m.call("get_board", .{ .boardId = b.id }), role);
        const all = rows(try m.call("list_boards", empty), "boards");
        try expect(all.len > 0);
        for (all) |v| try checkRole(v, role);
    }
}

pub fn TestQuiet() !void {
    const s = try start();
    const owner = try trusting(s);
    const linda = try newLinda(s);
    try expect(flag(try me(owner), "recap") and flag(try me(linda), "recap"));
    _ = try linda.ok("PATCH", "/api/v1/me", .{ .recap = false });
    _ = try linda.ok("PATCH", "/api/v1/me", .{ .color = "teal" });
    try expect(!flag(try me(linda), "recap") and flag(try me(owner), "recap"));
    _ = try linda.ok("PATCH", "/api/v1/me", .{ .recap = true });
    try expect(flag(try me(linda), "recap"));
}
fn header(headers: S, key: S) S {
    return (h.Response{ .status = 200, .body = "", .headers = headers }).header(key);
}
const Gravatar = struct {
    asked: std.atomic.Value(usize) = .init(0),
    invalid: std.atomic.Value(bool) = .init(false),
    redirect: S = "",
    fn moved(self: *Gravatar, _: S, _: S, _: S) !Reply {
        self.invalid.store(true, .release);
        return .{ .body = "" };
    }
    fn image(self: *Gravatar, path: S, headers: S, _: S) !Reply {
        _ = self.asked.fetchAdd(1, .monotonic);
        if (!eq(header(headers, "User-Agent"), "boardie") or !eq(@import("provider.zig").param(path, "d"), "404") or has(path, "@")) self.invalid.store(true, .release);
        const base = path[0 .. std.mem.findScalar(u8, path, '?') orelse path.len];
        for ([_]S{ email, "moved@example.com", "page@example.com", "huge@example.com" }, 0..) |address, i| {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(address, &hash, .{});
            if (!eq(base, fmt("/avatar/{x}", .{&hash}))) continue;
            switch (i) {
                0 => return .{ .body = files.picture(900, 300), .mime = "image/png" },
                1 => return .{ .body = "", .status = 302, .extra = fmt("Location: {s}\r\n", .{self.redirect}) },
                2 => return .{ .body = "<html>" },
                else => {
                    const huge = try h.a.alloc(u8, 6 << 20);
                    @memset(huge, 0);
                    return .{ .body = huge };
                },
            }
        }
        return .{ .status = 404, .body = "" };
    }
};
pub fn TestGravatar() !void {
    var g = Gravatar{};
    const other = try Mock.start(&g, Gravatar.moved);
    defer other.stop();
    g.redirect = other.url;
    const srv = try Mock.start(&g, Gravatar.image);
    defer srv.stop();
    const s = try h.start(&.{.{ "BOARDIE_GRAVATAR_URL", fmt("{s}/avatar/", .{srv.url}) }});
    const owner = try trusting(s);
    const path = "/api/v1/me/picture/gravatar";
    _ = try owner.fails(422, "POST", path, empty);
    _ = try owner.fails(422, "POST", path, .{ .email = "sam" });
    try expect(g.asked.load(.acquire) == 0);
    const who = try owner.ok("POST", path, .{ .email = " Sam@Example.com " });
    try expect(str(who, "picture").len > 0);
    try square(owner, picPath(who));
    const msg = try owner.fails(422, "POST", path, .{ .email = "nobody@example.com" });
    try expect(has(msg, "no picture for nobody@example.com"));
    _ = try owner.fails(422, "POST", path, .{ .email = "page@example.com" });
    _ = try owner.fails(422, "POST", path, .{ .email = "huge@example.com" });
    _ = try owner.fails(424, "POST", path, .{ .email = "moved@example.com" });
    try equal(str(who, "picture"), str(try me(owner), "picture"));
    _ = try owner.ok("PUT", pass, .{ .email = email, .password = "long enough 1" });
    _ = try owner.ok("POST", path, empty);
    _ = try s.from(outside).fails(401, "POST", path, .{ .email = email });
    srv.stop();
    try expect(!g.invalid.load(.acquire));
    _ = try owner.fails(424, "POST", path, empty);
}

pub fn TestAttemptsCountForThePerson() !void {
    const s = try start();
    const owner = try trusting(s);
    _ = try owner.ok("PUT", pass, right);
    const id, const code = try invite(owner, "Linda");
    const member = s.from("198.51.100.4");
    _ = try member.ok("POST", at(invites, code, "/join"), lindaLogin);
    const picked = s.from("192.168.1.31");
    _ = try picked.ok("POST", people, .{ .name = "Noor" });
    for ([_]*Client{ member, picked }) |c| {
        var last: usize = 0;
        for (0..25) |_| {
            _ = c.cookies.swapRemove("boardie-known");
            _ = try session(c);
            last = (try c.send("POST", sessionPath, wrong)).status;
        }
        try expect(last == 429);
    }
    _ = try owner.ok("DELETE", sessionPath, null);
    _ = try login(owner);
    try expect(!eq(idOf(try me(owner)), id));
}

const updates = "/api/v1/updates";
const checkUpdates = updates ++ "/check";
const Releases = struct {
    const Answer = enum(u8) { missing, forbidden, junk, latest, first, next };
    answer: std.atomic.Value(Answer) = .init(.missing),
    asked: std.atomic.Value(usize) = .init(0),
    leaked: std.atomic.Value(bool) = .init(false),
    fn serve(self: *Releases, path: S, headers: S, body: S) !Reply {
        _ = self.asked.fetchAdd(1, .monotonic);
        if (!eq(header(headers, "User-Agent"), "boardie") or has(path, "?") or body.len > 0 or header(headers, "Cookie").len > 0 or header(headers, "Referer").len > 0) self.leaked.store(true, .release);
        const tag: S = switch (self.answer.load(.acquire)) {
            .missing => return .{ .status = 404, .body = "{}" },
            .forbidden => return .{ .status = 403, .body = "{}" },
            .junk => return .{ .body = "<html>" },
            .latest => "latest",
            .first => "v0.10.0",
            .next => "v0.11.0",
        };
        return .{ .body = h.json(.{ .tag_name = tag, .html_url = fmt("https://github.com/x/releases/{s}", .{tag}), .body = "Faster **boards**\r\n\r\n<!-- Release notes generated using x -->\r\n\r\n## What's Changed", .published_at = "2026-12-24T10:00:00Z" }) };
    }
};
pub fn TestCheckForUpdates() !void {
    var gh = Releases{};
    const mock = try Mock.start(&gh, Releases.serve);
    defer mock.stop();
    const s = try h.start(&.{.{ "BOARDIE_RELEASES_URL", mock.url }});
    const owner = try s.setup();
    const initial = try get(owner, updates);
    try expect(!flag(initial, "daily") and field(initial, "checkedAt") == .null and gh.asked.load(.acquire) == 0);
    for ([_]Releases.Answer{ .forbidden, .junk, .latest }) |answerType| {
        gh.answer.store(answerType, .release);
        const msg = try owner.fails(424, "POST", checkUpdates, null);
        try expect(has(msg, "GitHub"));
    }
    gh.answer.store(.missing, .release);
    const v = try owner.ok("POST", checkUpdates, null);
    try expect(field(v, "latest") == .null and field(v, "checkedAt") != .null);
    const n = gh.asked.load(.acquire);
    _ = try owner.ok("POST", checkUpdates, null);
    try expect(gh.asked.load(.acquire) == n);
    const agent, _ = try s.agent(owner, "Script");
    _ = try agent.fails(403, "POST", checkUpdates, null);
    _ = try agent.fails(403, "PATCH", updates, .{ .daily = true });
    _ = try s.from(outside).fails(401, "GET", updates, null);
    try expect(!gh.leaked.load(.acquire));
}

pub fn TestCheckOffline() !void {
    const s = try h.start(&.{.{ "BOARDIE_RELEASES_URL", "http://127.0.0.1:1" }});
    const owner = try s.setup();
    const msg = try owner.fails(424, "POST", checkUpdates, null);
    try expect(has(msg, "internet connection"));
}

pub fn TestWhatIsNewHere() !void {
    var gh = Releases{};
    const mock = try Mock.start(&gh, Releases.serve);
    defer mock.stop();
    const installed = updates ++ "/installed";
    const s = try h.start(&.{ .{ "BOARDIE_RELEASES_URL", mock.url }, .{ "BOARDIE_TEST_VERSION", "0.10.0" } });
    const owner = try s.setup();
    // Without an answer, GitHub isn't asked again right away.
    gh.answer.store(.forbidden, .release);
    for (0..2) |_| try expect(has(try owner.fails(424, "GET", installed, null), "GitHub"));
    try expect(gh.asked.load(.acquire) == 1);
    try s.restart();
    gh.answer.store(.first, .release);
    const agent, _ = try s.agent(owner, "Script");
    _ = try agent.fails(403, "GET", installed, null);
    _ = try s.from(outside).fails(401, "GET", installed, null);
    try expect(gh.asked.load(.acquire) == 1);
    for (0..2) |_| {
        const v = try get(owner, installed);
        try equal("0.10.0", str(v, "version"));
        try equal("Faster **boards**", str(v, "notes"));
    }
    try expect(gh.asked.load(.acquire) == 2);
    // Another version, or one that somebody built, has no notes here, and doesn't get those of the latest.
    for ([_]S{ "0.9.0", "0.10.0+3", "" }) |version| {
        const other = try h.start(&.{ .{ "BOARDIE_RELEASES_URL", mock.url }, .{ "BOARDIE_TEST_VERSION", version }, .{ "BOARDIE_DATABASE_URL", s.database } });
        defer other.stop();
        _ = try (try login(other.from(outside))).fails(404, "GET", installed, null);
    }
    try expect(gh.asked.load(.acquire) == 2 and !gh.leaked.load(.acquire));
}
fn notice(c: *Client) !S {
    return str(field(try session(c), "update"), "version");
}
fn waitNotice(c: *Client, version: S) !void {
    for (0..200) |_| {
        if (eq(try notice(c), version)) return;
        h.sleep(10);
    }
    try equal(version, try notice(c));
}
fn yesterday(s: *Server) !void {
    _ = try s.sql(if (h.postgres) "UPDATE updates SET checked_at=now()-interval '25 hours'" else "UPDATE updates SET checked_at=(unixepoch()-90000)*1000000");
    try s.restart();
}

pub fn TestUpdateMessage() !void {
    var gh = Releases{};
    const mock = try Mock.start(&gh, Releases.serve);
    defer mock.stop();
    const s = try h.start(&.{ .{ "BOARDIE_RELEASES_URL", mock.url }, .{ "BOARDIE_TEST_VERSION", "0.9.0" } });
    const owner = try s.setup();
    const events = try login(s.from(outside));
    const stream = try events.follow("");
    gh.answer.store(.first, .release);
    h.sleep(50);
    try equal("", try notice(owner));
    _ = try owner.ok("PATCH", updates, .{ .daily = true });
    try waitNotice(owner, "0.10.0");
    try equal("Faster **boards**", str(field(try get(owner, updates), "latest"), "notes"));
    const e = try stream.next();
    try expect(has(e.data, "\"kind\":\"update\"") and has(e.data, "0.10.0"));
    // Other running versions see the very same cached release.
    for ([_]S{ "0.10.0", "0.11.0", "0.10.0+3", "", "0.9.0+3", "0.10.0-beta.1" }, 0..) |version, i| {
        const other = try h.start(&.{ .{ "BOARDIE_RELEASES_URL", mock.url }, .{ "BOARDIE_TEST_VERSION", version }, .{ "BOARDIE_DATABASE_URL", s.database } });
        defer other.stop();
        const user = try login(other.from(outside));
        try equal(if (i < 4) "" else "0.10.0", try notice(user));
    }
    _ = try owner.ok("POST", updates ++ "/dismiss", .{ .version = "0.10.0" });
    try expect(!has((try stream.next()).data, "\"value\""));
    try equal("", try notice(owner));
    stream.close();
    try yesterday(s);
    h.sleep(200);
    try equal("", try notice(owner));
    gh.answer.store(.next, .release);
    try yesterday(s);
    try waitNotice(owner, "0.11.0");
    _ = try owner.ok("POST", checkUpdates, null);
    try equal("", try notice(owner));
    try expect(!gh.leaked.load(.acquire));
}
