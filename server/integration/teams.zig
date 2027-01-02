//! Cross-team isolation, enrollment, beta, sharing, and account lifecycle.
const std = @import("std");
const h = @import("h.zig");
const Box = @import("mail.zig").Box;
const Provider = @import("provider.zig").Provider;
const files = @import("files.zig");
const clients = @import("clients.zig");
const S = h.S;
const V = h.V;
const C = *h.Client;
const Server = *h.Server;
const Pair = h.Pair;
const f = h.fmt;
const eq = h.eq;
const has = h.has;
const equal = h.equal;
const expect = h.expect;
const str = h.str;
const field = h.field;
const flag = h.flag;
const list = h.list;
const password = h.password;
const api = "/api/v1";
const invites = api ++ "/invites";
const people = api ++ "/people";
const boards = api ++ "/boards";
const cards = api ++ "/cards";
const agents = api ++ "/agents";
const nothing = "0197b2c4-5d6e-7f80-9a1b-2c3d4e5f6071";
const secret = "zebra";
fn cat(a: S, b: S) S {
    return f("{s}{s}", .{ a, b });
}
fn path(prefix: S, id: S, suffix: S) S {
    return f("{s}/{s}{s}", .{ prefix, id, suffix });
}
fn join(code: S) S {
    return path(invites, code, "/join");
}
fn after(text: S, sep: S) !S {
    return text[(std.mem.find(u8, text, sep) orelse return error.MissingSeparator) + sep.len ..];
}
fn tail(text: S) S {
    return text[(std.mem.findScalarLast(u8, text, '/') orelse unreachable) + 1 ..];
}
fn get(cl: C, url: S) !V {
    return cl.ok("GET", url, null);
}
fn ok(cl: C, method: S, url: S, body: anytype) !void {
    _ = try cl.ok(method, url, body);
}
fn fails(cl: C, status: usize, method: S, url: S, body: anytype) !void {
    _ = try cl.fails(status, method, url, body);
}
fn session(cl: C) !V {
    return get(cl, api ++ "/session");
}
fn person(cl: C) !V {
    return field(try session(cl), "person");
}
fn want(cl: C, state: S) !void {
    try equal(state, str(try session(cl), "state"));
}
fn named(cl: C, url: S, name: S) !V {
    for (list(try get(cl, url))) |row| if (eq(str(row, "name"), name)) return row;
    return .null;
}
fn login(cl: C, email: S) !void {
    try ok(cl, "POST", api ++ "/session", .{ .email = email, .password = password });
}
fn codeOf(cl: C, v: V) !S {
    const url = str(v, "url");
    const code = tail(url);
    try equal(cat(cl.server.url, "/join/"), url[0 .. url.len - code.len]);
    try expect(code.len == 19);
    return code;
}
const Invite = struct { id: S, code: S };
fn invite(cl: C, name: S) !Invite {
    const v = try cl.ok("POST", invites, .{ .name = name });
    return .{ .id = str(field(v, "person"), "id"), .code = try codeOf(cl, v) };
}
fn again(cl: C, id: S) !S {
    return codeOf(cl, try cl.ok("POST", path(people, id, "/invite"), null));
}
fn board(cl: C, name: S) !V {
    const b = try cl.ok("POST", boards, .{ .name = name });
    return get(cl, path(boards, str(b, "id"), ""));
}
fn command(s: Server, args: []const S) !S {
    const r = try s.command(args);
    if (r.code != 0) {
        std.debug.print("{s}: {s}\n", .{ args[0], r.err });
        return error.CommandFailed;
    }
    return std.mem.trim(u8, r.out, " \r\n");
}
fn digits(msg: S) ?S {
    var lines = std.mem.tokenizeAny(u8, msg, "\r\n");
    while (lines.next()) |line| {
        if (line.len != 6) continue;
        for (line) |ch| {
            if (!std.ascii.isDigit(ch)) break;
        } else return line;
    }
    return null;
}
fn word(s: S) bool {
    for (s) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_') return false;
    return s.len > 0;
}
pub fn shared(extra: []const Pair) !Shared {
    const box = try Box.start();
    errdefer box.stop();
    const env = box.env() ++ [_]Pair{.{ "BOARDIE_TEAMS", "true" }};
    return .{ .box = box, .s = try h.start(try std.mem.concat(h.a, Pair, &.{ &env, extra })) };
}
pub const Shared = struct {
    s: Server,
    box: *Box,
    pub fn stop(v: Shared) void {
        v.box.stop();
    }
    fn visitor(v: Shared) C {
        return v.s.from(h.outside);
    }
    fn link(v: Shared, name: S) !S {
        return tail(try command(v.s, &.{ "add-team", name }));
    }
    pub fn newTeam(v: Shared, name: S) !C {
        return v.come(try v.link(name), name);
    }
    pub fn come(v: Shared, code: S, name: S) !C {
        const cl = v.visitor();
        try v.confirm(cl, "POST", join(code), .{ .name = name, .email = cat(try std.mem.replaceOwned(u8, h.a, name, " ", "."), "@example.com"), .password = password });
        return cl;
    }
    fn mail(v: Shared, to: S) !S {
        const m = try v.box.next();
        try expect(has(m, f("To: <{s}>", .{to})));
        return m;
    }
    fn emailCode(v: Shared, to: S) !S {
        const m = try v.mail(to);
        const code = digits(m) orelse return error.NoCode;
        var links = std.mem.splitSequence(u8, m, cat(v.s.url, "/"));
        _ = links.next();
        while (links.next()) |url| {
            const i = std.mem.find(u8, url, f("#code={s}&email={s}", .{ code, h.escape(to) })) orelse continue;
            if (eq(url[0..i], "settings") or (std.mem.startsWith(u8, url, "join/") and i > 5 and word(url[5..i]))) return code;
        }
        return error.BadCodeLink;
    }
    fn confirm(v: Shared, cl: C, method: S, url: S, body: anytype) !void {
        try expect(flag(try cl.ok(method, url, body), "emailed"));
        var b = h.parse(h.json(body));
        try b.object.put(h.a, "emailCode", .{ .string = try v.emailCode(body.email) });
        try expect(!flag(try cl.ok(method, url, b), "emailed"));
    }
    fn seats(v: Shared, total: usize) !void {
        _ = try command(v.s, &.{ "seats", f("{d}", .{total}) });
    }
    fn left(v: Shared, total: i64, n: i64) !void {
        try checkSeats(try get(v.visitor(), api ++ "/seats"), total, n);
    }
    fn invited(v: Shared, to: S) !struct { code: S, msg: S } {
        const msg = try v.mail(to);
        const part = try after(msg, "/join/");
        var it = std.mem.tokenizeAny(u8, part, " \t\r\n");
        const tok = it.next() orelse return error.NoInvite;
        const code = if (std.mem.endsWith(u8, tok, "?no")) tok[0 .. tok.len - 3] else tok;
        try expect(code.len == 19 and word(code) and tok.len < part.len);
        return .{ .code = code, .msg = msg };
    }
};
pub fn TestTeamsLiveSideBySide() !void {
    const v = try shared(&.{});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const bob = try v.newTeam("Bob");
    for ([_]C{ ann, bob }) |cl| {
        const ss = try session(cl);
        try equal("open", str(ss, "state"));
        try expect(flag(field(ss, "person"), "owner") and !flag(ss, "askLocal"));
        try ok(cl, "POST", boards, .{ .name = "Home", .code = "HOME" });
        _ = try invite(cl, "Linda");
        _ = try v.s.agent(cl, "Codex");
        try expect(list(try get(cl, people)).len == 2);
    }
    const code = (try invite(bob, "Noor")).code;
    try ok(v.visitor(), "POST", join(code), .{ .name = "Noor", .email = "Ann@example.com", .password = password });
    const msg = try v.box.next();
    try expect(digits(msg) == null and has(msg, "already sign in"));
    const who = try get(v.visitor(), path(invites, code, ""));
    try equal("Noor", str(who, "name"));
    try equal("Bob", str(who, "by"));
    const cleo = try get(v.visitor(), path(invites, try v.link("Cleo"), ""));
    try equal("Cleo", str(cleo, "name"));
    try equal("", str(cleo, "by"));
    const noor = try v.come(code, "Noor");
    try ok(noor, "POST", boards, .{ .name = "Hers", .code = "HERS" });
    try ok(bob, "DELETE", path(people, str(try person(noor), "id"), ""), null);
    _ = try get(bob, boards ++ "/HERS");
    try fails(ann, 404, "GET", boards ++ "/HERS", null);
}
pub fn TestABoardCanBeFull() !void {
    const v = try shared(&.{.{ "BOARDIE_BOARD_PEOPLE", "3" }});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const b = try invite(ann, "Bo");
    const bo = try v.come(b.code, "Bo");
    const cy = try invite(ann, "Cy");
    const dee = try invite(ann, "Dee");
    const base = path(boards, str(field(try board(ann, "Plans"), "board"), "id"), "/people/");
    const read = .{ .role = "read" };
    try ok(ann, "PUT", cat(base, b.id), read);
    try ok(ann, "PUT", cat(base, cy.id), read);
    try fails(ann, 409, "PUT", cat(base, dee.id), read);
    try ok(ann, "PUT", cat(base, b.id), .{ .role = "write" });
    try ok(bo, "DELETE", cat(base, b.id), null);
    try ok(ann, "PUT", cat(base, dee.id), read);
}
fn about(cl: C) !Pair {
    return .{ (try cl.send("GET", "/agents.md", null)).body, cat((try cl.send("GET", "/api", null)).body, (try cl.send("GET", "/api/openapi.json", null)).body) };
}
pub fn TestGuidesForTeams() !void {
    const v = try shared(&.{});
    defer v.stop();
    const guide, const reference = try about((try h.start(&.{})).from(h.outside));
    const theirs, const short = try about(v.visitor());
    try expect(has(guide, "local network") and !has(theirs, "local network"));
    for ([_]S{ "New versions", "/updates/check", "/setup/skip", "/people/asks", "/people/{id}/pick", "Turn sign-in on the local network" }) |txt| try expect(has(reference, txt) and !has(short, txt));
    try expect(has(short, "/settings/sign-in") and has(short, "list-people"));
}
pub fn TestSharedInstallIsNobodys() !void {
    const v = try shared(&.{});
    defer v.stop();
    const near = v.s.from(h.home);
    try want(near, "signed-out");
    const ann = try v.newTeam("Ann");
    try want(near, "signed-out");
    const ss = try session(near);
    try expect(field(ss, "people") == .null and !flag(ss, "noPassword"));
    const bo = try v.come((try invite(ann, "Bo")).code, "Bo");
    const bot, _ = try v.s.agent(ann, "Codex");
    const pick = path(people, str(try person(ann), "id"), "/pick");
    for ([_]C{ near, v.visitor(), ann, bo, bot }) |cl| {
        try fails(cl, 404, "POST", api ++ "/setup", .{ .email = h.email, .password = password });
        try fails(cl, 404, "POST", api ++ "/setup/skip", .{ .hiddenIsLocal = true });
        try fails(cl, 404, "POST", people, .{ .name = "Eve" });
        try fails(cl, 404, "POST", pick, h.parse("{}"));
        try fails(cl, 404, "POST", api ++ "/me/ask", null);
        try fails(cl, 404, "GET", people ++ "/asks", null);
        try fails(cl, 404, "POST", people ++ "/asks/" ++ nothing, .{ .allow = true });
        try fails(cl, 404, "PATCH", api ++ "/settings/sign-in", .{ .localSignIn = "skip" });
        try fails(cl, 404, "PATCH", api ++ "/settings/sign-in", .{ .hiddenIsLocal = true });
        try fails(cl, 404, "GET", api ++ "/updates", null);
        try fails(cl, 404, "PATCH", api ++ "/updates", .{ .daily = true });
        try fails(cl, 404, "POST", api ++ "/updates/check", null);
        try fails(cl, 404, "POST", api ++ "/updates/dismiss", .{ .version = "1.0.0" });
    }
    try expect(list(try get(ann, people)).len == 2);
    try fails(ann, 403, "PUT", api ++ "/password", .{ .email = "eve@example.com", .password = password, .localSignIn = "skip" });
    const near2 = v.s.from(h.home);
    try login(near2, "ann@example.com");
    const how = try get(near2, api ++ "/settings/sign-in");
    try equal("ask", str(how, "localSignIn"));
    try expect(!field(how, "local").bool and !field(how, "hiddenIsLocal").bool and field(how, "notLocal") == .null);
    try expect((try v.s.command(&.{"reset-password"})).code != 0);
    const token = try after(try command(v.s, &.{ "reset-password", "ann@example.com" }), "#");
    try ok(near, "POST", api ++ "/password/reset", .{ .token = token, .password = "another good one" });
    try want(ann, "signed-out");
}
fn configCheck(s: Server, env: []const Pair, issue: S) !void {
    const r = try s.commandEnv(&.{ "reset-password", "nobody@example.com" }, env);
    if (issue.len == 0) try expect(r.code == 0 or has(r.err, "Nobody here")) else try expect(r.code != 0 and has(r.err, issue));
}
const multi = [_]Pair{ .{ "BOARDIE_TEAMS", "true" }, .{ "BOARDIE_SMTP_HOST", "localhost" }, .{ "BOARDIE_SMTP_FROM", "a@example.com" } };
const single = [_]Pair{.{ "BOARDIE_TEAMS", "false" }};
pub fn TestTeamsAreChosenAtTheStart() !void {
    const one = try h.start(&.{});
    const v = try shared(&.{});
    defer v.stop();
    try configCheck(one, &multi, "");
    try configCheck(one, &single, "");
    try expect((try one.command(&.{ "add-team", "Ann" })).code != 0);
    _ = try invite(try one.setup(), "Linda");
    _ = try v.newTeam("Ann");
    try configCheck(one, &single, "");
    try configCheck(v.s, &multi, "");
    try configCheck(one, &multi, "BOARDIE_TEAMS");
    try configCheck(v.s, &single, "BOARDIE_TEAMS");
}
pub fn TestTeamsNeedAMailServer() !void {
    const s = try h.start(&.{});
    try configCheck(s, &single, "");
    try configCheck(s, multi[0..1], "BOARDIE_SMTP_HOST");
}
pub fn TestLinkTitlesSetting() !void {
    const s = try h.start(&.{});
    const key = "BOARDIE_LINK_TITLES";
    for ([_]S{ "public", "all", "off" }) |x| try configCheck(s, &.{.{ key, x }}, "");
    try configCheck(s, &.{.{ key, "yes" }}, key);
    try configCheck(s, &(multi ++ [_]Pair{.{ key, "all" }}), key);
}
pub fn TestTermsNeedTeams() !void {
    const s = try h.start(&.{});
    const env = multi ++ terms;
    try configCheck(s, &env, "");
    try configCheck(s, &(env ++ single), "BOARDIE_TEAMS");
    try configCheck(s, &(env ++ [_]Pair{.{ "BOARDIE_TERMS_VERSION", "" }}), "BOARDIE_TERMS_VERSION");
    try configCheck(s, &(env ++ [_]Pair{.{ "BOARDIE_TERMS_URL", "example.com/terms" }}), "BOARDIE_TERMS_URL");
    try configCheck(s, &(env ++ [_]Pair{.{ "BOARDIE_TERMS_PRIVACY_URL", "javascript:alert(1)" }}), "BOARDIE_TERMS_PRIVACY_URL");
    const v = try shared(&.{});
    defer v.stop();
    try expect(field(try session(try v.newTeam("Ann")), "terms") == .null);
    try fails(v.visitor(), 401, "POST", api ++ "/me/terms", .{ .version = "1" });
}
const terms = [_]Pair{ .{ "BOARDIE_TERMS_VERSION", "2027-01-01" }, .{ "BOARDIE_TERMS_URL", "https://example.com/terms" }, .{ "BOARDIE_TERMS_PRIVACY_URL", "https://example.com/privacy" } };
const noorMail = "noor@example.com";
fn wrong(code: S) S {
    return f("{c}{s}", .{ if (code[0] == '9') @as(u8, '0') else code[0] + 1, code[1..] });
}
const Attempts = struct {
    s: Server,
    n: usize = 0,
    fn send(self: *Attempts, code: S, more: anytype) !h.Response {
        self.n += 1;
        const cl = self.s.from(f("203.0.113.{d}", .{self.n}));
        var body = h.parse(h.json(.{ .email = noorMail, .password = password }));
        if (self.n > 100) try body.object.put(h.a, "name", .{ .string = "Noor" });
        inline for (.{ "email", "emailCode", "password", "name" }) |key| if (@hasField(@TypeOf(more), key)) try body.object.put(h.a, key, .{ .string = @field(more, key) });
        const r = try cl.send("POST", join(code), body);
        if (self.n > 100 and (!@hasField(@TypeOf(more), "emailCode") or r.status != 200)) try want(cl, "signed-out");
        return r;
    }
    fn check(self: *Attempts, status: usize, code: S, more: anytype) !void {
        try std.testing.expectEqual(status, (try self.send(code, more)).status);
    }
};
pub fn TestEmailIsConfirmed() !void {
    const v = try shared(&.{});
    defer v.stop();
    const first = (try invite(try v.newTeam("Ann"), "Noor")).code;
    const second = (try invite(try v.newTeam("Bob"), "Noor")).code;
    var t = Attempts{ .s = v.s, .n = 100 };
    inline for (.{ .{ .name = "Ann" }, .{ .password = "short" }, .{ .email = "noor" } }) |b| try expect((try t.send(first, b)).status >= 400);
    const r = try t.send(first, .{});
    try expect(r.status == 200 and flag(h.parse(r.body), "emailed"));
    const code = try v.emailCode(noorMail);
    const unused = try t.send(first, .{});
    _ = try v.emailCode(noorMail);
    try equal(unused.body, (try t.send(first, .{ .email = "ann@example.com" })).body);
    _ = try v.box.next();
    try t.check(403, second, .{ .emailCode = code });
    try t.check(403, first, .{ .emailCode = code, .email = "eve@example.com" });
    try t.check(403, first, .{ .emailCode = wrong(code) });
    for ([_]S{ "noor@exampİle.com", "noor@Kexample.com" }) |email| {
        _ = try t.send(second, .{ .email = email });
        const testCode = digits(try v.box.next()) orelse return error.NoCode;
        for ([_]S{ "noor@exampile.com", "noor@kexample.com" }) |plain| try t.check(403, second, .{ .emailCode = testCode, .email = plain });
    }
    try t.check(200, first, .{ .emailCode = f(" {s} {s}", .{ code[0..3], code[3..] }), .email = "Noor@Example.com" });
    try login(v.visitor(), noorMail);
    _ = try t.send(second, .{});
    try expect(digits(try v.box.next()) == null);
}
pub fn TestGuessingEmailCodes() !void {
    const v = try shared(&.{});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const bob = try v.newTeam("Bob");
    var t = Attempts{ .s = v.s };
    const one = (try invite(ann, "Noor")).code;
    _ = try t.send(one, .{});
    const code = try v.emailCode(noorMail);
    const two = (try invite(ann, "Nora")).code;
    for (0..10) |i| try t.check(403, if (i % 2 == 0) one else two, .{ .emailCode = wrong(code) });
    try t.check(429, one, .{ .emailCode = code });
    for (0..4) |_| {
        try t.check(200, two, .{});
        _ = try v.emailCode(noorMail);
    }
    try t.check(429, two, .{});
    _ = try v.come((try invite(bob, "Noor")).code, "noor");
}
const broken = [_]Pair{.{ "BOARDIE_SMTP_PORT", "1" }};
pub fn TestEmailThatCantBeSent() !void {
    const v = try shared(&broken);
    defer v.stop();
    const target = join(try v.link("Ann"));
    for (0..7) |_| try fails(v.visitor(), 424, "POST", target, .{ .email = h.email, .password = password });
}
pub fn TestConfirmingInTheSettings() !void {
    const p = try Provider.start();
    defer p.stop();
    const v = try shared(&p.env());
    defer v.stop();
    p.invite = try v.link("Ann");
    const ann = v.visitor();
    _ = try p.visit(ann, false);
    try want(ann, "open");
    try v.confirm(ann, "PUT", api ++ "/password", .{ .email = "ann@example.com", .password = password });
    try expect(flag(try person(ann), "hasPassword"));
    try login(v.visitor(), "ann@example.com");
}
pub fn TestOneTeamConfirmsNothing() !void {
    const box = try Box.start();
    defer box.stop();
    const s = try h.start(&box.env());
    const linda = s.from(h.outside);
    try ok(linda, "POST", join((try invite(try s.setup(), "Linda")).code), .{ .email = "linda@example.com", .password = password });
    try want(linda, "open");
    try expect(box.empty());
}
fn checkSeats(v: V, total: i64, n: i64) !void {
    try std.testing.expectEqual(total, h.num(v, "seats"));
    try std.testing.expectEqual(n, h.num(v, "left"));
}
const each = [_]Pair{.{ "BOARDIE_BETA_INVITES_EACH", "1" }};
pub fn TestSeats() !void {
    const v = try shared(&each);
    defer v.stop();
    try fails(v.visitor(), 404, "GET", api ++ "/seats", null);
    try fails(v.visitor(), 404, "GET", api ++ "/seats/live", null);
    try v.seats(3);
    try v.left(3, 3);
    const ann = try v.newTeam("Ann");
    try v.left(3, 2);
    const bo = try invite(ann, "Bo");
    try v.left(3, 1);
    try fails(ann, 409, "POST", invites, .{ .name = "Cy" });
    _ = try v.come(bo.code, "Bo");
    try v.left(3, 1);
    try fails(ann, 409, "POST", invites, .{ .name = "Cy" });
    try ok(ann, "DELETE", path(people, bo.id, ""), null);
    try v.left(3, 2);
    const cy = try invite(ann, "Cy");
    const eve = try v.newTeam("Eve");
    try v.left(3, 0);
    try fails(eve, 409, "POST", invites, .{ .name = "Flo" });
    try expect((try v.s.command(&.{ "add-team", "Gus" })).code != 0);
    const code = try again(ann, cy.id);
    try v.seats(1);
    try v.left(1, 0);
    try want(eve, "open");
    _ = try v.come(code, "Cy");
    try v.left(1, 0);
    try v.seats(4);
    const flo = try invite(eve, "Flo");
    try v.left(4, 0);
    try ok(eve, "DELETE", path(people, flo.id, ""), null);
    try v.left(4, 1);
    const id = (try invite(eve, "Flo")).id;
    const expired: S = if (h.postgres) "now() - interval '2 minutes'" else "(unixepoch()-120)*1000000";
    _ = try v.s.sql(f("UPDATE people SET invite_until={s} WHERE id='{s}';", .{ expired, id }));
    try v.left(4, 1);
    _ = try v.link("Gus");
    try fails(eve, 409, "POST", path(people, id, "/invite"), null);
    try v.seats(5);
    _ = try again(eve, id);
    try v.left(5, 0);
}
pub fn TestSeatsNeedTeams() !void {
    const s = try h.start(&.{});
    try fails(s.from(h.outside), 404, "GET", api ++ "/seats", null);
    try expect((try s.command(&.{ "seats", "1" })).code != 0);
}
pub fn TestNoInvitesForEachUnlessSet() !void {
    const v = try shared(&.{});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    _ = try invite(ann, "Bo");
    const all = list(try get(ann, people));
    try expect(all.len == 2);
    for (all) |p| try expect(!p.object.contains("invitedByYou"));
}
pub fn TestEverybodyInvitesOne() !void {
    const v = try shared(&each);
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const b = try invite(ann, "Bo");
    const bo = try v.come(b.code, "Bo");
    try fails(ann, 409, "POST", invites, .{ .name = "Eve" });
    const first = try invite(bo, "Cy");
    try fails(bo, 409, "POST", invites, .{ .name = "Eve" });
    _ = try again(bo, first.id);
    const all = list(try get(bo, people));
    try expect(all.len == 3);
    for (all) |p| {
        const isCy = eq(str(p, "id"), first.id);
        try expect(flag(p, "invitedByYou") == isCy and (field(p, "inviteUntil") != .null) == isCy);
        try equal("", str(p, "email"));
    }
    try ok(bo, "DELETE", path(people, first.id, ""), null);
    const second = try invite(bo, "Cy");
    const cy = try v.come(second.code, "Cy");
    try fails(bo, 403, "DELETE", path(people, second.id, ""), null);
    try fails(bo, 403, "POST", path(people, second.id, "/invite"), null);
    try fails(cy, 403, "DELETE", path(people, b.id, ""), null);
    const dee = try invite(cy, "Dee");
    try fails(bo, 403, "DELETE", path(people, dee.id, ""), null);
    try fails(bo, 403, "POST", path(people, dee.id, "/invite"), null);
    const bot, _ = try v.s.agent(cy, "bot");
    try fails(bot, 403, "DELETE", path(people, dee.id, ""), null);
    _ = try again(ann, dee.id);
}
const live = api ++ "/seats/live";
fn update(st: *h.Stream, total: i64, n: i64) !void {
    while (true) {
        const e = try st.next();
        if (!eq(e.data, "{}")) return checkSeats(h.parse(e.data), total, n);
    }
}
pub fn TestSeatsAreLive() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.s.inside("heartbeat=1000");
    try v.seats(2);
    const cl = v.visitor();
    const st = try cl.stream(live);
    defer st.close();
    try equal("*", st.header("Access-Control-Allow-Origin"));
    try update(st, 2, 2);
    _ = try v.link("Ann");
    try update(st, 2, 1);
    try v.seats(50);
    try update(st, 50, 49);
    var more: [19]*h.Stream = undefined;
    var n: usize = 0;
    defer for (more[0..n]) |m| m.close();
    for (&more) |*m| {
        m.* = try cl.stream(live);
        n += 1;
    }
    try fails(cl, 429, "GET", live, null);
    _ = try get(v.s.from(h.home), api ++ "/seats");
}
pub fn TestSeatsAfterMissedEvents() !void {
    const v = try shared(&.{});
    defer v.stop();
    // Prepare the owner invitation before listening. Re-enable it without
    // producing the notification normally sent when a seat is taken.
    _ = try v.link("Ann");
    _ = try v.s.sql("UPDATE people SET invite_until=NULL WHERE name='Ann'");
    try v.seats(2);
    try v.s.restart();
    try v.s.inside("heartbeat=1000");
    const st = try v.visitor().stream(live);
    defer st.close();
    try update(st, 2, 2);
    _ = try v.s.sql(if (h.postgres) "UPDATE people SET invite_until=now()+interval '1 hour' WHERE name='Ann'" else "UPDATE people SET invite_until=(unixepoch()+3600)*1000000 WHERE name='Ann'");
    try update(st, 2, 1);
}
pub fn TestLastSeatGoesToOne() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(3);
    var jobs: [16]h.Process = undefined;
    for (&jobs, 0..) |*job, i| job.* = try h.spawn(&.{ h.env("BOARDIE_TEST_SERVER"), "add-team", f("{c}da", .{@as(u8, @intCast('A' + i))}) }, v.s.settings, "");
    var won: usize = 0;
    for (jobs) |j| {
        const r = try j.wait();
        if (r.code == 0) won += 1 else try expect(has(r.err, "no spots left"));
    }
    try expect(won == 3);
    try v.left(3, 0);
}
// Hold the database write lock until a separate add-team process has
// spent at least a second waiting, then commit a lower seat limit.
pub fn TestInvitingWaitsForTheSeats() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(1);
    const db = v.s.database;
    const mark = cat(h.tmp(), "/locked");
    const hold = f("{s} touch {s} && sleep 1.5\nCOMMIT;\n", .{ if (h.postgres) @as(S, "\\!") else ".shell", mark });
    const lock = if (h.postgres)
        try h.spawn(&.{ "psql", db, "-XqAt", "-v", "ON_ERROR_STOP=1" }, &.{}, cat("BEGIN; SELECT owner_id FROM streams WHERE owner_id='00000000-0000-0000-0000-000000000000' FOR UPDATE; UPDATE seats SET total=0;\n", hold))
    else
        try h.spawn(&.{ "sqlite3", "-cmd", ".timeout 5000", db[7..] }, &.{}, cat("BEGIN IMMEDIATE; UPDATE seats SET total=0;\n", hold));
    for (0..500) |_| {
        if (h.c.access(h.z(mark), 0) == 0) break;
        h.sleep(10);
    } else return error.NoLock;
    const job = try h.spawn(&.{ h.env("BOARDIE_TEST_SERVER"), "add-team", "Ann" }, v.s.settings, "");
    h.sleep(1000);
    try expect(h.c.waitpid(job.pid, null, h.c.WNOHANG) == 0);
    try expect((try lock.wait()).code == 0);
    const r = try job.wait();
    try expect(r.code != 0 and has(r.err, "no spots left"));
    try v.left(0, 0);
}
const waiting = api ++ "/waiting";
const confirmList = waiting ++ "/confirm";
const leaveList = waiting ++ "/leave";
const Entry = struct { email: S, code: S };
const Notice = struct { yes: ?Entry = null, no: ?Entry = null, msg: S };
fn listed(v: Shared, to: S) !Notice {
    const msg = try v.mail(to);
    var notice = Notice{ .msg = msg };
    var links = std.mem.tokenizeAny(u8, msg[0 .. std.mem.find(u8, msg, "text/html") orelse return error.NoHtml], " \r\n\t");
    while (links.next()) |url| {
        const leave = has(url, "/waiting/leave#");
        if (!leave and !has(url, "/waiting#")) continue;
        const code = try after(url, "#code=");
        const email = try after(code, "&email=");
        try expect(std.ascii.eqlIgnoreCase(h.escape(to), email));
        const e = Entry{ .email = to, .code = code[0..std.mem.findScalar(u8, code, '&').?] };
        if (leave) notice.no = e else notice.yes = e;
    }
    return notice;
}
fn waitFor(v: Shared, from: S, email: S) !void {
    try ok(v.s.from(from), "POST", waiting, .{ .email = email });
    try ok(v.visitor(), "POST", confirmList, (try listed(v, email)).yes.?);
}
fn waitingFor(v: Shared, emails: S) !void {
    try equal(emails, try v.s.sql("SELECT email FROM waiting ORDER BY at,id"));
}
fn ask(v: Shared, from: S, email: S) !S {
    const r = try v.s.from(from).send("POST", waiting, .{ .email = email });
    return f("{d}{s}", .{ r.status, r.body });
}
pub fn TestWaitingList() !void {
    const v = try shared(&.{});
    defer v.stop();
    const cl = v.visitor();
    try fails(cl, 404, "POST", waiting, .{ .email = noorMail });
    try v.seats(2);
    _ = try v.newTeam("Ann");
    const first = try ask(v, "203.0.113.1", "Noor@example.com");
    const m = try listed(v, "Noor@example.com");
    const yes = m.yes.?;
    const no = m.no.?;
    try waitingFor(v, "");
    try fails(cl, 422, "POST", confirmList, .{ .email = "eve@example.com", .code = yes.code });
    for ([_]S{ cat("9", yes.code), no.code, "" }) |code| try fails(cl, 422, "POST", confirmList, .{ .email = yes.email, .code = code });
    for (0..2) |_| {
        try ok(cl, "POST", confirmList, yes);
        try waitingFor(v, "Noor@example.com");
    }
    try v.left(2, 1);
    try equal(first, try ask(v, "203.0.113.2", noorMail));
    const known = try listed(v, noorMail);
    try expect(known.yes == null and known.no != null and has(known.msg, "already on the waiting list"));
    try equal(first, try ask(v, "203.0.113.3", "Ann@example.com"));
    const used = try listed(v, "Ann@example.com");
    try expect(used.yes == null and used.no == null and has(used.msg, "/sign-in"));
    try fails(cl, 422, "POST", leaveList, .{ .email = noorMail, .code = yes.code });
    for (0..2) |_| {
        try ok(cl, "POST", leaveList, no);
        try waitingFor(v, "");
    }
    try fails(cl, 422, "POST", waiting, .{ .email = "noor" });
}
pub fn TestWaitingListFromAnotherSite() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(5);
    const ann = try v.newTeam("Ann");
    ann.head = &.{ .{ "Origin", "https://example.org" }, .{ "Sec-Fetch-Site", "cross-site" } };
    const pre = try ann.raw("OPTIONS", waiting, "", &.{ .{ "Access-Control-Request-Method", "POST" }, .{ "Access-Control-Request-Headers", "content-type" } });
    const allow = "Access-Control-Allow-Origin";
    try expect(pre.status == 204);
    try equal("*", pre.header(allow));
    try equal("Content-Type", pre.header("Access-Control-Allow-Headers"));
    try equal("", pre.header("Access-Control-Allow-Credentials"));
    const r = try ann.send("POST", waiting, .{ .email = noorMail });
    try expect(r.status == 204);
    try equal("*", r.header(allow));
    _ = try listed(v, noorMail);
    for ([_]S{ confirmList, leaveList, invites }) |url| {
        const other = try ann.send("POST", url, .{ .email = noorMail });
        try expect(other.status >= 400 and other.header(allow).len == 0);
    }
    ann.head = &.{};
    try want(ann, "open");
}
pub fn TestManyOnTheWaitingList() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(1);
    for (0..3) |i| {
        try ok(v.s.from(f("203.0.113.{d}", .{i})), "POST", waiting, .{ .email = noorMail });
        _ = try listed(v, noorMail);
    }
    try fails(v.s.from("203.0.113.9"), 429, "POST", waiting, .{ .email = "NOOR+more@example.com" });
    for (0..10) |i| {
        const email = f("noor{d}@example.com", .{i});
        try ok(v.visitor(), "POST", waiting, .{ .email = email });
        _ = try listed(v, email);
    }
    try fails(v.visitor(), 429, "POST", waiting, .{ .email = "eve@example.com" });
    try expect(v.box.empty());
}
pub fn TestComingInEndsTheWait() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(5);
    const ann = try v.newTeam("Ann");
    try waitFor(v, "203.0.113.1", "Noor@example.com");
    const code = (try invite(ann, "Noor")).code;
    try waitingFor(v, "Noor@example.com");
    try v.confirm(v.s.from("203.0.113.2"), "POST", join(code), .{ .name = "Noor", .email = noorMail, .password = password });
    try waitingFor(v, "");
}
const pending = " FROM people WHERE id=owner_id AND removed_at IS NULL AND last_active_at IS NULL AND password_hash='' AND oidc_subject='' AND invite_hash IS NOT NULL";
const Admin = struct {
    proc: h.Process,
    cl: C,
    fn start(s: Server) !Admin {
        const addr = try h.freeAddress();
        const copy = try h.a.create(h.Server);
        copy.* = s.*;
        copy.url = cat("http://", addr);
        copy.address = addr;
        const cl = copy.from("");
        const proc = try h.spawn(&.{h.env("BOARDIE_TEST_ADMIN")}, try std.mem.concat(h.a, Pair, &.{ s.settings, &.{.{ "BOARDIE_ADMIN_LISTEN", addr }} }), "");
        errdefer proc.stop();
        for (0..200) |_| {
            const r = cl.send("GET", "/", null) catch {
                h.sleep(25);
                continue;
            };
            try expect(r.status == 200);
            return .{ .proc = proc, .cl = cl };
        }
        std.debug.print("admin {s}\n", .{try h.read(proc.err)});
        return error.Admin;
    }
    fn post(ad: Admin, url: S, email: S, status: usize, why: S) !void {
        const r = try ad.cl.raw("POST", url, cat("email=", h.escape(email)), &.{.{ "Content-Type", "application/x-www-form-urlencoded" }});
        errdefer std.debug.print("{s}: {s}\n", .{ url, r.body[0..@min(1000, r.body.len)] });
        try std.testing.expectEqual(status, r.status);
        try expect(has(r.body, why));
    }
};
pub fn TestSpotsThatCantBeSent() !void {
    const v = try shared(&broken);
    defer v.stop();
    try v.seats(2);
    try fails(v.visitor(), 424, "POST", waiting, .{ .email = noorMail });
    const ad = try Admin.start(v.s);
    defer ad.proc.stop();
    try ad.post("/invitations", noorMail, 400, "sent");
    try v.left(2, 2);
    try equal("0", try v.s.sql("SELECT COUNT(*)" ++ pending));
}
pub fn TestInvitingFromTheWaitingList() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(3);
    _ = try v.newTeam("Ann");
    try waitFor(v, "203.0.113.1", noorMail);
    try waitFor(v, "203.0.113.2", "eve@example.com");
    try waitFor(v, "203.0.113.3", "flo@example.com");
    const ad = try Admin.start(v.s);
    defer ad.proc.stop();
    const noorPath = path("/waiting", try v.s.sql("SELECT id FROM waiting ORDER BY at,id LIMIT 1"), "/invite");
    const floPath = path("/waiting", try v.s.sql("SELECT id FROM waiting ORDER BY at,id LIMIT 1 OFFSET 2"), "/invite");
    try ad.post(noorPath, "", 303, "");
    const fresh: S = if (h.postgres) "created_at>now()-interval '1 minute' AND invite_until>now()+interval '6 days'" else "created_at>(unixepoch()-60)*1000000 AND invite_until>(unixepoch()+6*86400)*1000000";
    try equal(noorMail, try v.s.sql(cat("SELECT invite_email" ++ pending ++ " AND ", fresh)));
    const first = try v.invited(noorMail);
    try expect(has(first.msg, "Your spot on Boardie is ready"));
    try waitingFor(v, "eve@example.com\nflo@example.com");
    try v.left(3, 1);
    try ad.post("/invitations", "NOOR@example.com", 400, "already has an invitation");
    try ad.post("/invitations", "ann@example.com", 400, "already uses Boardie");
    try ad.post(noorPath, "", 404, "");
    try ad.post("/invitations", "eve@example.com", 303, "");
    const eve = try v.invited("eve@example.com");
    try ad.post(floPath, "", 400, "no spots left");
    try waitingFor(v, "flo@example.com");
    const n = path("/invitations", try v.s.sql("SELECT id" ++ pending ++ " AND invite_email='noor@example.com'"), "");
    const e = path("/invitations", try v.s.sql("SELECT id" ++ pending ++ " AND invite_email='eve@example.com'"), "");
    try ad.post(cat(n, "/again"), "", 303, "");
    const second = try v.invited(noorMail);
    const cl = v.visitor();
    try fails(cl, 404, "GET", path(invites, first.code, ""), null);
    try v.left(3, 0);
    _ = try v.s.sql(if (h.postgres) "UPDATE people SET invite_until=now()-interval '1 minute' WHERE invite_email='eve@example.com'" else "UPDATE people SET invite_until=(unixepoch()-60)*1000000 WHERE invite_email='eve@example.com'");
    try ad.post(floPath, "", 303, "");
    _ = try v.invited("flo@example.com");
    try ad.post(cat(e, "/again"), "", 400, "no spots left");
    try fails(cl, 404, "GET", path(invites, eve.code, ""), null);
    try expect(v.box.empty());
    const info = try get(cl, path(invites, second.code, ""));
    try equal("", str(info, "name"));
    try equal("", str(info, "by"));
    try equal(noorMail, str(info, "email"));
    try ok(cl, "POST", join(second.code), .{ .name = "Noor", .email = noorMail, .password = password });
    try want(cl, "open");
    try ad.post(cat(n, "/withdraw"), "", 404, "");
    try ad.post(cat(e, "/withdraw"), "", 303, "");
    try equal("flo@example.com", try v.s.sql("SELECT invite_email" ++ pending));
    try v.left(3, 0);
}
const exportPath = api ++ "/me/export";
const Archive = std.StringHashMapUnmanaged(S);
fn download(cl: C) !Archive {
    const r = try cl.send("GET", exportPath, null);
    try expect(r.status == 200);
    try equal("application/zip", r.header("Content-Type"));
    const zip = cat(h.tmp(), "/data.zip");
    try h.write(zip, r.body);
    const names = try h.run(&.{ "unzip", "-Z1", zip }, &.{}, "");
    try expect(names.code == 0);
    var it = std.mem.tokenizeScalar(u8, names.out, '\n');
    var all: Archive = .empty;
    while (it.next()) |name| {
        const res = try h.run(&.{ "unzip", "-p", zip, name }, &.{}, "");
        try expect(res.code == 0);
        if (std.mem.endsWith(u8, name, ".json")) _ = h.parse(res.out);
        try all.put(h.a, name, res.out);
    }
    return all;
}
fn accepted(s: Server, versions: S) !void {
    try equal(versions, try s.sql("SELECT version FROM accepted_terms ORDER BY at,person_id"));
    const near: S = if (h.postgres) "abs(extract(epoch FROM now()-at))<=60" else "abs(unixepoch()-at/1000000)<=60";
    try equal("0", try s.sql(cat("SELECT count(*) FROM accepted_terms WHERE NOT ", near)));
}
fn changed(cl: C) !bool {
    const agreed = field(try session(cl), "terms");
    try expect(agreed != .null);
    return flag(agreed, "changed");
}
pub fn TestTerms() !void {
    const p = try Provider.start();
    defer p.stop();
    const v = try shared(&(terms ++ p.env()));
    defer v.stop();
    const ann = v.visitor();
    const first = terms[0][1];
    const second = "2027-06-01";
    const current = field(try session(ann), "terms");
    try equal(first, str(current, "version"));
    try equal(terms[1][1], str(current, "url"));
    try equal(terms[2][1], str(current, "privacy"));
    try expect(!flag(current, "changed"));
    const url = join(try v.link("Ann"));
    try fails(ann, 422, "POST", url, .{ .name = "Ann", .email = "ann@example.com", .password = password });
    try fails(ann, 422, "POST", url, .{ .name = "Ann", .email = "ann@example.com", .password = password, .terms = "2026-01-01" });
    try expect(v.box.empty());
    try accepted(v.s, "");
    try v.confirm(ann, "POST", url, .{ .name = "Ann", .email = "ann@example.com", .password = password, .terms = first });
    try accepted(v.s, first);
    try expect(!try changed(ann));
    p.invite = try v.link("Bob");
    const bob = v.visitor();
    _ = try p.visit(bob, false);
    try want(bob, "signed-out");
    p.terms = first;
    _ = try p.visit(bob, false);
    try want(bob, "open");
    try accepted(v.s, "2027-01-01\n2027-01-01");
    const bot, _ = try v.s.agent(ann, "Bot");
    try v.s.inside("terms=" ++ second);
    try expect(try changed(ann));
    _ = try get(bot, boards);
    try fails(bot, 403, "POST", api ++ "/me/terms", .{ .version = second });
    try fails(ann, 422, "POST", api ++ "/me/terms", .{ .version = first });
    for (0..2) |_| try ok(ann, "POST", api ++ "/me/terms", .{ .version = second });
    try expect(!try changed(ann) and try changed(bob));
    const account = (try download(bob)).get("account.json").?;
    try expect(has(account, "\"version\": \"2027-01-01\"") and !has(account, second));
    try accepted(v.s, "2027-01-01\n2027-01-01\n2027-06-01");
    try ok(bob, "POST", api ++ "/me/delete", h.parse("{}"));
    try want(bob, "signed-out");
    try accepted(v.s, "2027-01-01\n2027-06-01");
}
const Sent = struct { id: S, msg: S, code: S };
fn sendInvite(v: Shared, cl: C, name: S, email: S) !Sent {
    const data = try cl.ok("POST", invites, .{ .name = name, .email = email });
    const p = field(data, "person");
    try expect(str(data, "url").len == 0 and field(p, "inviteUntil") != .null);
    const msg = try v.invited(email);
    return .{ .msg = msg.msg, .code = msg.code, .id = str(p, "id") };
}
pub fn TestInvitesByEmail() !void {
    const v = try shared(&.{});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const bob = try v.newTeam("Bob");
    const first = try sendInvite(v, ann, "Noor", noorMail);
    try expect(has(first.msg, "Ann@example.com wants to share") and has(first.msg, path("/join", first.code, "?no")));
    try equal(noorMail, str(try named(ann, people, "Noor"), "email"));
    const noor = v.visitor();
    try equal(noorMail, str(try get(noor, path(invites, first.code, "")), "email"));
    try v.confirm(noor, "POST", join(first.code), .{ .name = "Noor", .email = "other@example.com", .password = password });
    const mila = v.visitor();
    try ok(mila, "POST", join((try sendInvite(v, ann, "Mila", "mila@example.com")).code), .{ .name = "Mila", .email = "Mila@Example.com", .password = password });
    try want(mila, "open");
    try expect(v.box.empty());
    const flo = try sendInvite(v, ann, "Flo", "flo@example.com");
    const shown = try again(ann, flo.id);
    try fails(v.visitor(), 404, "GET", path(invites, flo.code, ""), null);
    try equal("", str(try named(ann, people, "Flo"), "email"));
    try v.confirm(v.s.from("203.0.113.8"), "POST", join(shown), .{ .name = "Flo", .email = "flo@example.com", .password = password });
    const gus = try sendInvite(v, ann, "Gus", "gus@example.com");
    const data = try ann.ok("POST", path(people, str(try named(ann, people, "Gus"), "id"), "/invite"), .{ .email = "gus@example.com" });
    const code = (try v.invited("gus@example.com")).code;
    try expect(str(data, "url").len == 0 and !eq(code, gus.code));
    try fails(v.s.from(h.home), 404, "GET", path(invites, gus.code, ""), null);
    _ = try get(v.s.from(h.home), path(invites, code, ""));
    try expect(has((try sendInvite(v, bob, "Noor", "mila@example.com")).msg, "You already sign in to Boardie"));
    try fails(ann, 422, "POST", invites, .{ .name = "Hal", .email = "hal" });
    try expect((try named(ann, people, "Hal")) == .null);
    for (list(try get(mila, people))) |p| try equal("", str(p, "email"));
}
pub fn TestManyInvitesToOneAddress() !void {
    const v = try shared(&.{});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    _ = try sendInvite(v, ann, "Noor", noorMail);
    const url = path(people, str(try named(ann, people, "Noor"), "id"), "/invite");
    for (0..4) |_| {
        try equal("", str(try ann.ok("POST", url, .{ .email = noorMail }), "url"));
        _ = try v.invited(noorMail);
    }
    try expect(str(try ann.ok("POST", url, .{ .email = noorMail }), "url").len > 0);
    try expect(str(try ann.ok("POST", invites, .{ .name = "Nora", .email = "noor+2@example.com" }), "url").len > 0);
    try expect(v.box.empty());
}
pub fn TestInvitesByEmailWithoutTeams() !void {
    const box = try Box.start();
    defer box.stop();
    const v = Shared{ .s = try h.start(&box.env()), .box = box };
    const owner = try v.s.setup();
    try ok(owner, "PATCH", api ++ "/me", .{ .name = "Sam" });
    const b = .{ .name = "Linda", .email = "linda@example.com" };
    try ok(owner, "POST", invites, b);
    const msg = try v.invited(b.email);
    try expect(has(msg.msg, "Sam wants to share") and !has(msg.msg, "?no"));
    const linda = v.visitor();
    try ok(linda, "POST", join(msg.code), .{ .email = b.email, .password = password });
    try want(linda, "open");
    const gone = try h.start(&(box.env() ++ broken));
    const data = try (try gone.setup()).ok("POST", invites, b);
    try equal("", str(field(data, "person"), "email"));
    _ = try get(gone.from(h.outside), path(invites, tail(str(data, "url")), ""));
    try fails(try (try h.start(&.{})).setup(), 422, "POST", invites, b);
}
pub fn TestSayingNoToAnInvite() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(4);
    const ann = try v.newTeam("Ann");
    const url = path(invites, (try sendInvite(v, ann, "Noor", noorMail)).code, "");
    try v.left(4, 2);
    const noor = v.visitor();
    try ok(noor, "DELETE", url, null);
    try v.left(4, 3);
    try expect((try named(ann, people, "Noor")) == .null);
    try fails(noor, 404, "GET", url, null);
    try fails(noor, 404, "DELETE", url, null);
    const link = try v.link("Bob");
    const bob = try v.come(link, "Bob");
    try fails(v.visitor(), 404, "DELETE", path(invites, link, ""), null);
    try want(bob, "open");
    const cy = try v.link("Cy");
    try v.left(4, 1);
    try ok(v.visitor(), "DELETE", path(invites, cy, ""), null);
    try v.left(4, 2);
    try equal("0", try v.s.sql("SELECT count(*)" ++ pending));
}
const operations = @import("access.zig").operations;
const Team = struct {
    owner: C,
    other: C,
    bot: C,
    ids: std.StringHashMapUnmanaged(S) = .empty,

    fn id(t: Team, key: S) S {
        return t.ids.get(key) orelse @panic("unknown ID");
    }
    fn put(t: *Team, key: S, value: S) !void {
        try expect(value.len > 0);
        try t.ids.put(h.a, key, value);
    }
    fn make(t: *Team, key: S, url: S, body: anytype) !S {
        const value = str(try t.owner.ok("POST", url, body), "id");
        try t.put(key, value);
        return value;
    }
    fn all(t: Team) !S {
        var out: std.ArrayList(u8) = .empty;
        const b = t.id("board");
        for ([_]C{ t.owner, t.other }) |cl| {
            for ([_]S{ boards, path(boards, b, "?include=descriptions&include=comments"), path(boards, b, "/activity"), path(cards, t.id("card"), ""), path(cards, t.id("archived"), ""), api ++ "/archive", people, agents, api ++ "/settings/sign-in" }) |url| {
                try out.print(h.a, "{s}\n{s}\n", .{ url, (try cl.send("GET", url, null)).body });
            }
        }
        return out.items;
    }
    fn fill(t: Team, url: S, real: bool) !S {
        var buf: std.ArrayList(u8) = .empty;
        var parts = std.mem.splitScalar(u8, url, '/');
        var last = parts.first();
        while (parts.next()) |part| {
            try buf.append(h.a, '/');
            if (std.mem.startsWith(u8, part, "{")) {
                var key = std.mem.trim(u8, part, "{}");
                if (eq(key, "id")) key = if (eq(last, "people")) "person" else if (eq(last, "history")) last else last[0 .. last.len - 1];
                const value = t.ids.get(key) orelse {
                    std.debug.print("Missing {s} in {s}\n", .{ key, url });
                    return error.UnknownId;
                };
                try buf.appendSlice(h.a, if (real or eq(key, "version")) value else nothing);
            } else try buf.appendSlice(h.a, part);
            last = part;
        }
        return buf.items;
    }
};
fn team(v: Shared, name: S) !Team {
    const ann = try v.newTeam(cat(name, " Ann"));
    const bo = cat(name, " Bo");
    const other = try v.come((try invite(ann, bo)).code, bo);
    const cy = try invite(ann, cat(name, " Cy"));
    const bot, const agent = try v.s.agent(ann, cat(name, " bot"));
    var t = Team{ .owner = ann, .other = other, .bot = bot };
    try t.put("owner", str(try person(ann), "id"));
    try t.put("person", str(try person(other), "id"));
    try t.put("invited", cy.id);
    try t.put("agent", agent);
    const view = try board(ann, cat(name, " plans"));
    const b = str(field(view, "board"), "id");
    const l = str(h.rows(view, "lists")[0], "id");
    try t.put("board", b);
    try t.put("list", l);
    try ok(ann, "PATCH", path(boards, b, ""), .{ .code = try std.ascii.allocUpperString(h.a, name) });
    try ok(ann, "PUT", path(path(boards, b, "/people"), t.id("person"), ""), .{ .role = "write" });
    const url = path(api ++ "/lists", l, "/cards");
    const card = try t.make("card", url, .{ .title = cat(name, " card"), .description = cat(name, " first") });
    try ok(ann, "PATCH", path(cards, card, ""), .{ .description = cat(name, " second"), .assignee = cat(name, " bot") });
    const check = try t.make("checklist", path(cards, card, "/checklists"), .{ .name = cat(name, " checklist") });
    _ = try t.make("view", path(boards, b, "/views"), .{ .name = cat(name, " view"), .due = .{"late"} });
    _ = try t.make("item", path(api ++ "/checklists", check, "/items"), .{ .text = cat(name, " item") });
    _ = try t.make("link", path(cards, card, "/links"), .{ .url = cat("https://example.com/", name), .name = cat(name, " link") });
    _ = try t.make("comment", path(cards, card, "/comments"), .{ .text = cat(name, " comment") });
    const status, const file = try files.upload(ann, card, "", cat(name, ".png"), files.picture(400, 300));
    try expect(status == 200 or status == 201);
    try t.put("attachment", str(file, "id"));
    const old = try t.make("archived", url, .{ .title = cat(name, " old card") });
    try ok(ann, "POST", path(cards, old, "/archive"), null);
    for (h.rows(try get(ann, path(cards, card, "")), "history")) |row| if (flag(row, "hasPrevious")) try t.put("history", str(row, "id"));
    try expect(t.ids.contains("history"));
    try t.put("version", str(try files.setPicture(other, files.picture(60, 60)), "picture"));
    return t;
}
fn steady(raw: S) !S {
    var buf: std.ArrayList(u8) = .empty;
    var parts = std.mem.splitSequence(u8, raw, ",\"lastActiveAt\":\"");
    try buf.appendSlice(h.a, parts.first());
    while (parts.next()) |part| try buf.appendSlice(h.a, try after(part, "\""));
    return buf.items;
}
fn isolated(cl: C, method: S, url: S, body: anytype) !void {
    const r = try cl.send(method, url, body);
    errdefer std.debug.print("{s} {s}: {d} {s}\n", .{ method, url, r.status, r.body });
    try expect(r.status >= 400 and r.status < 500 and !has(try std.mem.replaceOwned(u8, h.a, r.body, "zebra Bo", ""), secret));
}
fn hidden(cl: C, url: S) !void {
    const r = try cl.send("GET", url, null);
    try expect(!has(try std.ascii.allocLowerString(h.a, r.body), secret));
}
pub fn TestTeamsCantReachEachOther() !void {
    const v = try shared(&.{});
    defer v.stop();
    const us = try team(v, secret);
    const them = try team(v, "yak");
    const before = try us.all();
    try expect(has(before, "zebra second") and has(before, "zebra comment"));
    const stream = try them.owner.follow("");
    defer stream.close();
    const visitors = [_]C{ them.owner, them.other, them.bot };
    var tried: usize = 0;
    outer: for (try operations(v.s, nothing)) |op| {
        if (!has(op.path, "{")) continue;
        for ([_]S{ "/invites/{code}", "/approvals/{id}", "/people/asks/{id}", "/people/{id}/pick" }) |skip| if (has(op.path, skip)) continue :outer;
        tried += 1;
        var body = op.body;
        if (body == .object) {
            for ([_]S{ "after", "replace", "color" }) |key| _ = body.object.swapRemove(key);
            for ([_]Pair{ .{ "code", "XY" }, .{ "assignee", "me" }, .{ "url", "https://example.com" } }) |kv| if (body.object.contains(kv[0])) try body.object.put(h.a, kv[0], .{ .string = kv[1] });
            if (std.mem.endsWith(u8, op.path, "/activity/seen")) try body.object.put(h.a, "after", .{ .integer = 0 });
        }
        for (visitors) |cl| {
            const a = try cl.send(op.method, try us.fill(op.path, true), body);
            const b = try cl.send(op.method, try us.fill(op.path, false), body);
            errdefer std.debug.print("{s} {s} {d}: {s}\n", .{ op.method, op.path, a.status, a.body });
            try expect(a.status == b.status and a.status >= 400 and a.status < 500);
            try equal(a.body, b.body);
            if (cl == them.owner and !std.mem.endsWith(u8, op.path, "/attachments")) try expect(a.status == 404);
        }
    }
    try expect(tried >= 40);
    try expect((try files.upload(them.owner, us.id("card"), "", "x.png", files.picture(10, 10)))[0] == 404);
    for ([_]S{ "/boards/{id}", "/boards/{id}/activity", "/cards/{id}", "/cards/{id}/history", "/lists/{id}/cards", "/attachments/{id}/file", "/attachments/{id}/preview", "/history/{id}/description", "/people/{id}/picture/{version}" }) |url| {
        try expect((try us.owner.send("GET", try us.fill(cat(api, url), true), null)).status < 300);
    }
    const card = them.id("card");
    const other = us.id("card");
    const l = them.id("list");
    const theirs = us.id("list");
    const mine = path(boards, them.id("board"), "/people/");
    const create = path(api ++ "/lists", l, "/cards");
    for (visitors) |cl| {
        try isolated(cl, "POST", path(cards, card, "/move"), .{ .listId = theirs });
        try isolated(cl, "POST", path(cards, card, "/move"), .{ .listId = l, .after = other });
        try isolated(cl, "POST", path(cards, other, "/move"), .{ .listId = l });
        try isolated(cl, "POST", path(api ++ "/lists", l, "/move"), .{ .after = theirs });
        try isolated(cl, "POST", create, .{ .title = "x", .after = other });
        for ([_]S{ us.id("person"), us.id("agent") }) |id| {
            try isolated(cl, "POST", create, .{ .title = "x", .assignee = id });
            try isolated(cl, "PATCH", path(cards, card, ""), .{ .assignee = id });
        }
        try isolated(cl, "PATCH", path(cards, card, ""), .{ .assignee = "zebra Bo" });
        try isolated(cl, "PATCH", cards, .{ .cards = .{ .{ .card = card, .title = "x" }, .{ .card = other, .title = "x" } } });
        try isolated(cl, "PATCH", cards, .{ .cards = .{.{ .card = other, .comment = "x" }} });
        try isolated(cl, "PATCH", cards, .{ .cards = .{.{ .card = card, .listId = theirs }} });
        try isolated(cl, "PATCH", cat(path(boards, them.id("board"), "/views/"), us.id("view")), .{ .name = "x" });
        try isolated(cl, "PUT", cat(mine, us.id("person")), .{ .role = "read" });
        try isolated(cl, "PUT", cat(mine, us.id("owner")), .{ .role = "admin" });
        try isolated(cl, "PUT", cat(mine, us.id("invited")), .{ .role = "read" });
        try isolated(cl, "PUT", cat(path(boards, us.id("board"), "/people/"), them.id("person")), .{ .role = "admin" });
        for ([_]S{ cat(cards ++ "?text=zebra&board=", us.id("board")), cat(api ++ "/events?board=", us.id("board")), api ++ "/events?board=ZEBRA", boards ++ "/ZEBRA", cards ++ "/ZEBRA-1", api ++ "/b/ZEBRA" }) |url| try isolated(cl, "GET", url, null);
        try isolated(cl, "POST", api ++ "/password", .{ .current = password, .password = password, .pauseAgents = .{us.id("agent")} });
        try isolated(cl, "POST", boards, .{ .name = "x", .id = us.id("board") });
        try isolated(cl, "POST", create, .{ .title = "x", .id = other });
        try isolated(cl, "POST", path(cards, card, "/comments"), .{ .text = "x", .id = us.id("comment") });
        try isolated(cl, "POST", path(cards, card, "/links"), .{ .url = "https://example.com/x", .name = "x", .id = us.id("link") });
        for ([_]S{ api ++ "/session", boards, people, agents, api ++ "/archive", cards ++ "?text=zebra", cards ++ "?counts=true", cat(cards ++ "?counts=true&person=nobody&person=", us.id("person")), "/", "/b/ZEBRA", "/b/ZEBRA-1" }) |url| try hidden(cl, url);
    }
    try equal(try steady(before), try steady(try us.all()));
    try ok(us.owner, "POST", path(cards, other, "/working"), h.parse("{}"));
    try ok(us.owner, "POST", path(cards, other, "/comments"), .{ .text = "zebra news" });
    try ok(us.owner, "PATCH", api ++ "/me", .{ .name = "zebra Annie" });
    _ = try invite(us.owner, "zebra Di");
    try ok(us.owner, "PATCH", api ++ "/me", .{ .name = "zebra Ann" });
    try ok(them.owner, "PATCH", path(cards, card, ""), .{ .title = "the end" });
    while (true) {
        const e = try stream.next();
        try expect(!has(e.data, secret) and !has(e.data, us.id("owner")));
        if (has(e.data, "the end")) break;
    }
}
const protocol = "2025-11-25";
fn toolArgs(us: Team, tool: V, kind: S, real: bool) !V {
    const schema = field(tool, "inputSchema");
    const props = field(schema, "properties");
    if (kind.len > 0) return h.parse(h.json(.{ .type = kind, .id = if (real) us.id(kind) else nothing }));
    var args = h.parse("{}");
    for (h.rows(schema, "required")) |k| {
        const key = h.string(k);
        const value: V = if (std.mem.endsWith(u8, key, "Id") and us.ids.contains(key[0 .. key.len - 2])) .{ .string = if (real) us.id(key[0 .. key.len - 2]) else nothing } else if (eq(key, "cards")) h.parse(h.json(.{.{ .cardId = if (real) us.id("card") else nothing, .comment = "x" }})) else .{ .string = if (eq(key, "url")) "https://example.com" else "x" };
        try args.object.put(h.a, key, value);
    }
    if (field(props, "title") != .null) try args.object.put(h.a, "title", .{ .string = "x" });
    if (eq(str(tool, "name"), "find_cards")) {
        try args.object.put(h.a, "text", .{ .string = "x" });
        try args.object.put(h.a, "boardId", .{ .string = if (real) us.id("board") else nothing });
    }
    return args;
}
pub fn TestTeamsCantReachEachOtherOverMCP() !void {
    const v = try shared(&.{});
    defer v.stop();
    const us = try team(v, secret);
    const them = try team(v, "yak");
    const before = try us.all();
    const m = try clients.mcp(them.bot, protocol);
    var tried: usize = 0;
    for (try m.tools()) |tool| {
        const name = str(tool, "name");
        const typed = for (h.rows(field(tool, "inputSchema"), "required")) |k| {
            if (eq(h.string(k), "type")) break true;
        } else false;
        const kinds: []const S = if (typed) &.{ "card", "list", "board" } else &.{""};
        for (kinds) |kind| {
            const real = try toolArgs(us, tool, kind, true);
            const none = try toolArgs(us, tool, kind, false);
            const r, const text = try m.invoke(name, real);
            errdefer std.debug.print("{s} {s}: {s}\n", .{ name, h.json(real), text });
            try expect(!has(text, secret));
            if (eq(h.json(real), h.json(none))) {
                try expect(eq(name, "list_boards") or eq(name, "list_archive") or eq(name, "create_board") or eq(name, "assigned_cards"));
                continue;
            }
            tried += 1;
            _, const other = try m.invoke(name, none);
            try expect(flag(r, "isError") and has(text, "doesn’t exist"));
            try equal(other, text);
        }
    }
    try expect(tried >= 25);
    const own = try clients.mcp(us.bot, protocol);
    try m.fails("doesn’t exist", "get_board", .{ .boardId = "ZEBRA" });
    try m.fails("doesn’t exist", "get_card", .{ .cardId = "ZEBRA-1" });
    _ = try own.call("get_board", .{ .boardId = "ZEBRA" });
    _ = try own.call("get_card", .{ .cardId = "ZEBRA-1" });
    try equal(try steady(before), try steady(try us.all()));
}
const paused = "Your access is paused";
const pw = api ++ "/password";
fn end(st: *h.Stream) !void {
    _ = st.nextMs(3000) catch |e| if (e == error.Closed) return else return e;
    return error.StreamStillOpen;
}
fn change(cl: C, st: *h.Stream) !void {
    const b = try cl.ok("POST", boards, .{ .name = "Home" });
    try expect(has((try st.next()).data, str(b, "id")));
}
fn pause(owner: C, id: S, yes: bool) !void {
    try ok(owner, "PATCH", path(agents, id, ""), .{ .paused = yes });
}
fn refused(r: h.Response) !void {
    try expect(r.status == 403 and has(r.body, paused) and r.header("WWW-Authenticate").len == 0);
}
pub fn TestPausedAgents() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent, const id = try clients.reader(owner, "Watcher");
    const other, const otherId = try s.agent(owner, "Other");
    const b = str(field(try board(owner, "Plans"), "board"), "id");
    _ = try get(agent, boards);
    const before = try named(owner, agents, "Watcher");
    const a = try agent.follow("");
    defer a.close();
    const one = try agent.follow(cat("?board=", b));
    defer one.close();
    const two = try other.follow("");
    defer two.close();
    try pause(owner, id, true);
    try end(one);
    try end(a);
    try change(other, two);
    var tried: usize = 0;
    for (try operations(s, b)) |op| {
        var url = op.path;
        while (std.mem.findScalar(u8, url, '{')) |i| url = cat(cat(url[0..i], b), try after(url[i..], "}"));
        try refused(try agent.send(op.method, url, null));
        tried += 1;
    }
    try expect(tried >= 60);
    try refused(try agent.send("POST", "/mcp", .{ .jsonrpc = "2.0", .id = 1, .method = "tools/list" }));
    const now = try named(owner, agents, "Watcher");
    try expect(flag(now, "paused") and flag(now, "readOnly"));
    try equal(str(before, "lastActiveAt"), str(now, "lastActiveAt"));
    for ([_]C{ agent, other }) |cl| {
        for ([_]S{ id, otherId }) |target| {
            for ([_]bool{ true, false }) |yes| try fails(cl, 403, "PATCH", path(agents, target, ""), .{ .paused = yes });
        }
        try fails(cl, 403, "POST", pw, .{ .current = password, .password = "another good one", .pauseAgents = .{otherId} });
    }
    try ok(owner, "PATCH", path(agents, id, ""), .{ .name = "Looker" });
    try fails(agent, 403, "GET", boards, null);
    try pause(owner, id, false);
    _ = try get(agent, boards);
    _ = try (try clients.mcp(agent, "2026-07-28")).call("list_boards", h.parse("{}"));
    try fails(agent, 403, "POST", boards, .{ .name = "Mine" });
    for ([_]S{ "Looker", "Other" }) |name| try expect(!flag(try named(owner, agents, name), "paused"));
}
pub fn TestPausedApprovedAgent() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const agent = s.from(h.outside);
    const id = try clients.register(agent, &.{"http://localhost/callback"});
    const verifier = clients.fresh();
    const q = try clients.approve(owner, clients.ask(s, id, &.{ .{ "code_challenge", clients.challenge(verifier) }, .{ "resource", s.url } }), "Claude Code", &.{});
    const status, const first = try clients.form(agent, "/oauth/token", &.{ .{ "grant_type", "authorization_code" }, .{ "code", str(q, "code") }, .{ "client_id", id }, .{ "code_verifier", verifier }, .{ "redirect_uri", "http://localhost:4567/callback" }, .{ "resource", s.url } });
    try expect(status == 200);
    const st = try s.withKey(str(first, "access_token")).follow("");
    defer st.close();
    const g = str(try named(owner, agents, "Claude Code"), "id");
    try pause(owner, g, true);
    try end(st);
    const result, const second = try clients.form(agent, "/oauth/token", &.{ .{ "grant_type", "refresh_token" }, .{ "refresh_token", str(first, "refresh_token") }, .{ "client_id", id } });
    try expect(result == 200);
    const cl = s.withKey(str(second, "access_token"));
    for ([_]S{ boards, api ++ "/session", "/mcp" }) |url| try expect(has(try cl.fails(403, "GET", url, null), paused));
    try pause(owner, g, false);
    _ = try get(cl, boards);
}
pub fn TestPausingWithThePassword() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const one, const id = try s.agent(owner, "One");
    const two, _ = try s.agent(owner, "Two");
    const second = "another good one";
    try fails(owner, 422, "POST", pw, .{ .current = "not this one", .password = second, .pauseAgents = .{id} });
    try fails(owner, 404, "POST", pw, .{ .current = password, .password = second, .pauseAgents = .{ id, nothing } });
    _ = try get(one, boards);
    try login(s.from(h.outside), h.email);
    try ok(owner, "POST", pw, .{ .current = password, .password = second });
    _ = try get(one, boards);
    const a = try one.follow("");
    defer a.close();
    const b = try two.follow("");
    defer b.close();
    try ok(owner, "POST", pw, .{ .current = second, .password = "a third password", .pauseAgents = .{try std.ascii.allocUpperString(h.a, id)} });
    try end(a);
    try change(two, b);
    try fails(one, 403, "GET", boards, null);
    for ([_]S{ "a fourth password", password }, 0..) |pass, i| {
        const token = try after(try command(s, &.{"reset-password"}), "#");
        const cl = s.from("198.51.100.9");
        try fails(cl, 422, "POST", pw ++ "/reset", .{ .token = "nope", .password = pass, .pauseAgents = true });
        try ok(cl, "POST", pw ++ "/reset", .{ .token = token, .password = pass, .pauseAgents = i == 1 });
        try ok(owner, "POST", api ++ "/session", .{ .email = h.email, .password = pass });
        if (i == 0) _ = try get(two, boards);
    }
    try end(b);
    try fails(two, 403, "GET", boards, null);
    for ([_]S{ "One", "Two" }) |name| try expect(flag(try named(owner, agents, name), "paused"));
}
pub fn TestCommandLineWhenPaused() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const script, const id = try s.agent(owner, "Script");
    _ = try board(owner, "Plans");
    const env = clients.cliHome(s, script.key);
    const w = try clients.watch(env, &.{});
    defer w.stop();
    try w.until(true, "Watching for changes after ");
    try pause(owner, id, true);
    const o = try h.run(&.{ h.env("BOARDIE_TEST_CLI"), "board", "list" }, env, "");
    try expect(o.code == 1 and has(o.err, paused) and !has(o.err, "boardie login"));
    try w.until(true, paused);
    try pause(owner, id, false);
    try w.until(true, "Connected again.");
    try ok(owner, "POST", boards, .{ .name = "Later" });
    try w.until(false, "Later");
}
pub fn TestPausedTeams() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.s.inside("heartbeat=1000");
    const us = try team(v, secret);
    const them = try team(v, "yak");
    const before = try us.all();
    const streams = [_]*h.Stream{ try us.owner.follow(""), try us.other.follow(""), try us.bot.follow("") };
    const theirs = try them.owner.follow("");
    defer theirs.close();
    const email = "zebra.ann@example.com";
    try expect((try v.s.command(&.{ "pause-team", email, repeated(501) })).code != 0);
    _ = try command(v.s, &.{ "pause-team", email, " Write to us. \n" });
    for (streams) |st| try end(st);
    for ([_]C{ us.owner, us.other }) |cl| {
        const ss = try session(cl);
        try equal("paused", str(ss, "state"));
        try expect(field(ss, "person") == .null);
        try equal("Write to us.", str(field(ss, "paused"), "message"));
        for ([_]S{ "/", "/b/ZEBRA", "/settings" }) |url| try hidden(cl, url);
    }
    try expect(has(try us.bot.fails(403, "GET", "/mcp", null), paused));
    const stranger = v.visitor();
    var tried: usize = 0;
    for (try operations(v.s, nothing)) |op| {
        if (eq(op.method, "DELETE") and eq(op.path, api ++ "/session")) continue;
        var raw = op.path;
        for ([_]Pair{ .{ "/invites/{code}", "/invites/x" }, .{ "/approvals/{id}", "/approvals/" ++ nothing }, .{ "/asks/{id}", "/asks/" ++ nothing } }) |kv| raw = try std.mem.replaceOwned(u8, h.a, raw, kv[0], kv[1]);
        const url = try us.fill(raw, true);
        if (eq(url, live)) continue;
        if (eq(url, exportPath)) {
            try fails(us.bot, 403, op.method, url, null);
            const all = try download(us.other);
            try expect(all.count() >= 3 and has(all.get("account.json").?, "zebra.Bo@example.com"));
            continue;
        }
        try expect(has(try us.bot.fails(403, op.method, url, op.body), paused));
        const r = try stranger.send(op.method, url, op.body);
        if (r.status != 401 or !has(r.body, "use a valid key")) continue;
        tried += 1;
        for ([_]C{ us.owner, us.other }) |cl| try expect(has(try cl.fails(403, op.method, url, op.body), "team is paused"));
    }
    try expect(tried >= 60);
    const back = v.visitor();
    try ok(back, "DELETE", api ++ "/session", null);
    try login(back, "zebra.Ann@example.com");
    try want(back, "paused");
    try ok(them.owner, "PATCH", path(cards, them.id("card"), ""), .{ .title = "going on" });
    try expect(has((try theirs.next()).data, "going on"));
    for (0..2) |_| _ = try command(v.s, &.{ "resume-team", "zebra.bo@example.com" });
    try want(us.owner, "open");
    _ = try get(us.bot, boards);
    try equal(try steady(before), try steady(try us.all()));
}
pub fn TestOnlyTeamsCanBePaused() !void {
    const s = try h.start(&.{});
    const owner = try s.setup();
    const one = try s.command(&.{ "pause-team", h.email, "" });
    try expect(one.code != 0 and has(one.err, "one team"));
    try want(owner, "open");
    const none = try s.command(&.{ "pause-team", "nobody@example.com", "" });
    try expect(none.code != 0 and has(none.err, "Nobody here"));
}
fn repeated(n: usize) S {
    const data = h.a.alloc(u8, n) catch unreachable;
    @memset(data, 'x');
    return data;
}
fn curl(cl: C, url: S, args: []const S) !h.Process {
    var argv: std.ArrayList(S) = .empty;
    try argv.appendSlice(h.a, &.{ "curl", "-sS", "-H", "Expect:", "--max-time", "15", cat(cl.server.url, url) });
    for (try cl.headers(&.{})) |line| try argv.appendSlice(h.a, &.{ "-H", line });
    try argv.appendSlice(h.a, args);
    return h.spawn(argv.items, &.{}, "");
}
fn cardFor(cl: C) !Pair {
    const l = str(h.rows(try board(cl, "Files"), "lists")[0], "id");
    const url = path(api ++ "/lists", l, "/cards");
    return .{ url, str(try cl.ok("POST", url, .{ .title = "With files" }), "id") };
}
fn stored(dir: S) !struct { count: usize, bytes: usize } {
    const r = try h.run(&.{ "find", dir, "-type", "f" }, &.{}, "");
    try expect(r.code == 0);
    var sizes = std.mem.tokenizeScalar(u8, r.out, '\n');
    var n: usize = 0;
    var total: usize = 0;
    while (sizes.next()) |size| {
        n += 1;
        const fd = h.c.open(h.z(size), h.c.O_RDONLY | h.c.O_CLOEXEC);
        if (fd >= 0) {
            defer _ = h.c.close(fd);
            total += @intCast(h.c.lseek(fd, 0, h.c.SEEK_END));
        }
    }
    return .{ .count = n, .bytes = total };
}
fn tryUpload(cl: C, card: S, data: S) !void {
    for (0..250) |_| {
        if ((try files.upload(cl, card, "", "a.bin", data))[0] == 200) return;
        h.sleep(20);
    }
    return error.StillFull;
}
fn removeCard(cl: C, id: S) !void {
    try ok(cl, "POST", path(cards, id, "/archive"), null);
    try ok(cl, "DELETE", path(cards, id, ""), null);
}
pub fn TestFilesOfATeamAreLimited() !void {
    const v = try shared(&.{.{ "BOARDIE_TEAM_FILES_MB", "2" }});
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const kim = try v.newTeam("Kim");
    const url, const card = try cardFor(ann);
    _, const theirs = try cardFor(kim);
    const data = repeated(500 << 10);
    const file = cat(h.tmp(), "/a.bin");
    try h.write(file, data);
    var jobs: [8]h.Process = undefined;
    for (&jobs) |*job| job.* = try curl(ann, path(cards, card, "/attachments"), &.{ "-F", cat("file=@", file), "-w", "%{http_code}" });
    var fit: usize = 0;
    var first: S = "";
    for (jobs) |job| {
        const r = try job.wait();
        try expect(r.code == 0);
        if (std.mem.endsWith(u8, r.out, "200")) {
            fit += 1;
            first = str(h.parse(r.out[0 .. r.out.len - 3]), "id");
        } else try expect(std.mem.endsWith(u8, r.out, "413"));
    }
    try expect(fit == 4 and (try stored(v.s.files)).count == 4);
    try expect((try files.upload(ann, card, "", "a.bin", data))[0] == 413);
    try expect((try files.upload(kim, theirs, "", "a.bin", data))[0] == 200);
    try ok(ann, "PATCH", path(cards, card, ""), .{ .title = "Still works" });
    try ok(ann, "DELETE", path(api ++ "/attachments", first, ""), null);
    try tryUpload(ann, card, data);
    try removeCard(ann, card);
    const next = str(try ann.ok("POST", url, .{ .title = "Another" }), "id");
    try tryUpload(ann, next, data);
    for (0..12) |_| {
        const id = str((try files.upload(ann, next, "", "a.bin", data))[1], "id");
        if (id.len > 0) try ok(ann, "DELETE", path(api ++ "/attachments", id, ""), null);
    }
    const trash = (try stored(cat(v.s.files, "/trash"))).bytes;
    try expect(trash >= 500 << 10 and trash <= 2 << 20);
}
const limited = [_]Pair{.{ "BOARDIE_TEAM_TEXT_MB", "1" }};
pub fn TestDescriptionsOfNewCardsAreLimited() !void {
    const v = try shared(&limited);
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const url, _ = try cardFor(ann);
    const b = .{ .title = "New", .description = repeated(40000) };
    for (0..30) |_| {
        if ((try ann.send("POST", url, b)).status == 413) return;
        h.sleep(20);
    }
    return error.NoLimit;
}
pub fn TestTextOfATeamIsLimited() !void {
    const v = try shared(&limited);
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const kim = try v.newTeam("Kim");
    const bot, _ = try v.s.agent(ann, "Bot");
    const url, const card = try cardFor(ann);
    _, const theirs = try cardFor(kim);
    const long = repeated(40000);
    var n: usize = 0;
    while ((try bot.send("POST", path(cards, card, "/comments"), .{ .text = long })).status == 200) : (n += 1) try expect(n <= 30);
    try expect(n >= 20);
    const b = .{ .title = "New", .description = long };
    try expect(has(try ann.fails(413, "POST", url, b), "1 MB of text"));
    try ok(kim, "POST", path(cards, theirs, "/comments"), .{ .text = long });
    try fails(ann, 413, "PATCH", cards, .{ .cards = .{.{ .cardId = card, .comment = long }} });
    try (try clients.mcp(bot, protocol)).fails("1 MB of text", "add_comment", .{ .cardId = card, .text = long });
    const id = str(list(try get(ann, agents))[0], "id");
    try pause(ann, id, true);
    try pause(ann, id, false);
    try removeCard(ann, card);
    for (0..250) |_| {
        if ((try ann.send("POST", url, b)).status == 200) return;
        h.sleep(20);
    }
    return error.StillFull;
}
fn private(all: Archive) bool {
    var names = all.keyIterator();
    while (names.next()) |name| if (std.mem.endsWith(u8, name.*, " Private/board.json")) return true;
    return false;
}
pub fn TestDownloadYourData() !void {
    const v = try shared(&.{});
    defer v.stop();
    const us = try team(v, secret);
    const them = try team(v, "yak");
    _ = try board(us.owner, "Private");
    for ([_]S{ "../../evil.txt", "CON", "a:b?.txt", "A-b-.txt", "a:b?.txt" }) |name| {
        const status, _ = try files.upload(us.owner, us.id("card"), "", name, name);
        try expect(status == 200 or status == 201);
    }
    try ok(us.owner, "POST", path(cards, us.id("card"), "/links"), .{ .url = "https://example.com/plan", .name = "The plan" });
    const all = try download(us.other);
    const at = "ZEBRA zebra plans/";
    try expect(all.count() == 10 and all.contains("account.json") and all.contains("picture.jpg"));
    for ([_]S{ "board.json", "board.md", "files/ZEBRA-1 CON", "files/ZEBRA-1 a-b-.txt", "files/ZEBRA-1 A-b- (2).txt", "files/ZEBRA-1 a-b- (3).txt", "files/ZEBRA-1 evil.txt", "files/ZEBRA-1 zebra.png" }) |name| try expect(all.contains(cat(at, name)));
    try equal(files.picture(400, 300), all.get(at ++ "files/ZEBRA-1 zebra.png").?);
    const rows = h.rows(h.parse(all.get(at ++ "board.json").?), "cards");
    try expect(rows.len == 2 and field(rows[1], "archivedAt") != .null);
    const card = rows[0];
    try equal("zebra second", str(card, "description"));
    try equal("zebra comment", str(h.rows(card, "comments")[0], "text"));
    try equal("zebra item", str(h.rows(h.rows(card, "checklists")[0], "items")[0], "text"));
    for (h.rows(card, "links")) |l| {
        if (eq(str(l, "url"), "https://example.com/plan")) break;
    } else return error.MissingLink;
    try expect(h.rows(card, "files").len == 6);
    for (h.rows(card, "files")) |file| try expect(all.get(cat(at, str(file, "file"))).?.len > 0);
    for (h.rows(card, "history")) |entry| {
        if (eq(str(entry, "previousDescription"), "zebra first")) break;
    } else return error.MissingHistory;
    for ([_]S{ "Link: [The plan](<https://example.com/plan>)", "# zebra plans", "### ZEBRA-1 zebra card", "- [ ] zebra item", "> zebra comment", "### ZEBRA-2 zebra old card\n\nArchived on" }) |part| try expect(has(all.get(at ++ "board.md").?, part));
    const account = all.get("account.json").?;
    try expect(has(account, "zebra.Bo@example.com") and !has(account, "argon") and !has(account, "Hash"));
    try expect(!private(all) and private(try download(us.owner)));
    var it = (try download(them.owner)).iterator();
    while (it.next()) |item| try expect(!has(try std.ascii.allocLowerString(h.a, cat(item.key_ptr.*, item.value_ptr.*)), secret));
    try fails(us.bot, 403, "GET", exportPath, null);
    try fails(v.visitor(), 401, "GET", exportPath, null);
}
pub fn TestOneDownloadAtATime() !void {
    const s = try h.start(&.{.{ "BOARDIE_MAX_UPLOAD_MB", "40" }});
    const owner = try s.setup();
    _, const card = try cardFor(owner);
    try expect((try files.upload(owner, card, "", "large.bin", repeated(30 << 20)))[0] == 200);
    const headers = cat(h.tmp(), "/hd");
    {
        const slow = try curl(owner, exportPath, &.{ "--limit-rate", "1k", "-D", headers });
        defer slow.stop();
        for (0..500) |_| {
            if (has(h.read(headers) catch "", " 200 ")) break;
            h.sleep(10);
        } else return error.NoDownload;
        try fails(owner, 429, "GET", exportPath, null);
    }
    for (0..50) |_| {
        if ((try owner.send("GET", exportPath, null)).status == 200) return;
        h.sleep(50);
    }
    return error.DownloadBusy;
}
const leaving = api ++ "/me/leaving";
const removeMe = api ++ "/me/delete";
fn drain(st: *h.Stream) !void {
    while (true) _ = st.next() catch |e| if (e == error.Closed) return else return e;
}
fn passing(boardId: S, adminId: S) !V {
    var b = h.parse(h.json(.{ .password = password, .forgetName = !eq(adminId, nothing), .admins = h.parse("{}") }));
    try b.object.getPtr("admins").?.object.put(h.a, boardId, .{ .string = adminId });
    return b;
}
pub fn TestDeleteYourAccount() !void {
    const v = try shared(&.{});
    defer v.stop();
    const us = try team(v, secret);
    const bo = us.other;
    _ = try get(bo, path(boards, str(field(try board(bo, "Alone"), "board"), "id"), ""));
    const bot, _ = try v.s.agent(bo, "Codex");
    const id = str(field(try board(bo, "Passed"), "board"), "id");
    const url = path(boards, id, "");
    try ok(bo, "PUT", path(cat(url, "/people"), us.id("owner"), ""), .{ .role = "read" });
    const card = path(cards, us.id("card"), "");
    try ok(bo, "POST", cat(card, "/comments"), .{ .text = "bye" });
    const info = try get(bo, leaving);
    const passed = h.rows(info, "passed");
    try expect(h.num(info, "stay") == 1 and passed.len == 1 and h.rows(info, "invited").len == 0);
    try equal("[\"Alone\"]", h.json(field(info, "deleted")));
    try equal(id, str(passed[0], "id"));
    try equal("zebra Ann", str(h.rows(passed[0], "to")[0], "name"));
    try fails(bo, 422, "POST", removeMe, h.parse("{}"));
    try fails(bo, 422, "POST", removeMe, .{ .password = "wrong password" });
    try fails(bo, 409, "POST", removeMe, try passing(id, nothing));
    try fails(bot, 403, "POST", removeMe, .{ .password = password });
    const second = v.visitor();
    try login(second, "zebra.Bo@example.com");
    const stream = try second.follow("");
    defer stream.close();
    try ok(bo, "POST", removeMe, try passing(id, us.id("owner")));
    for ([_]C{ bo, second, bot }) |cl| try fails(cl, 401, "GET", boards, null);
    try drain(stream);
    try fails(v.visitor(), 401, "POST", api ++ "/session", .{ .email = "zebra.Bo@example.com", .password = password });
    _ = try get(us.owner, url);
    try ok(us.owner, "PATCH", url, .{ .name = "Mine now" });
    const text = (try us.owner.send("GET", card, null)).body;
    try expect(has(text, "bye") and has(text, "Someone who left") and !has(text, "zebra Bo"));
    const kept = try us.owner.follow("?after=0");
    defer kept.close();
    while (true) {
        const e = try kept.next();
        try expect(!has(e.data, "zebra Bo"));
        if (has(e.data, "\"person.removed\"")) break;
    }
}
pub fn TestInvitesWhileLeaving() !void {
    const v = try shared(&.{});
    defer v.stop();
    try v.seats(100);
    try v.left(100, 100);
    for (0..3) |_| {
        const ann = try v.newTeam("Ann");
        const id = str(try person(ann), "id");
        var jobs: [12]h.Process = undefined;
        for (&jobs, 0..) |*job, i| job.* = try curl(ann, invites, &.{ "-H", "Content-Type: application/json", "-d", h.json(.{ .name = f("Guest {d}", .{i}) }) });
        _ = try command(v.s, &.{ "delete-team", id, "--yes" });
        for (jobs) |job| try expect((try job.wait()).code == 0);
        try noTeam(v, id);
    }
    try v.left(100, 100);
}
fn noTeam(v: Shared, which: S) !void {
    const r = try v.s.command(&.{ "delete-team", which });
    try expect(r.code != 0 and (has(r.err, "no team") or has(r.err, "Nobody here")));
}
pub fn TestTheOwnerOfAnInstallStays() !void {
    const s = try h.start(&.{});
    const owner = s.from(h.home);
    try ok(owner, "POST", api ++ "/setup/skip", null);
    try ok(owner, "PATCH", api ++ "/me", .{ .name = "Sam" });
    try fails(owner, 409, "GET", leaving, null);
    try fails(owner, 409, "POST", removeMe, .{ .password = password });
    const linda = s.from("192.168.1.30");
    try ok(linda, "POST", people, .{ .name = "Linda", .color = "rose" });
    _ = try board(linda, "Hers");
    const eve = s.from(h.home);
    try ok(eve, "POST", path(people, str(try person(linda), "id"), "/pick"), null);
    try fails(eve, 403, "POST", removeMe, h.parse("{}"));
    try ok(linda, "POST", removeMe, h.parse("{}"));
    try expect((try named(owner, people, "Linda")) == .null);
    try want(linda, "who");
}
pub fn TestATeamWithoutItsOwner() !void {
    const v = try shared(&each);
    defer v.stop();
    const ann = try v.newTeam("Ann");
    const bo = try v.come((try invite(ann, "Bo")).code, "Bo");
    _ = try board(ann, "Hers");
    try ok(ann, "POST", removeMe, .{ .password = password });
    _ = try board(bo, "His");
    const code = (try invite(bo, "Cy")).code;
    try equal("Bo", str(try get(v.visitor(), path(invites, code, "")), "by"));
    const cy = try v.come(code, "Cy");
    const dee = try invite(cy, "Dee");
    try equal("[\"Dee\"]", h.json(field(try get(cy, leaving), "invited")));
    try ok(cy, "POST", removeMe, .{ .password = password });
    try fails(v.visitor(), 404, "GET", path(invites, dee.code, ""), null);
    try fails(bo, 404, "DELETE", path(people, dee.id, ""), null);
}
fn counts(s: Server) !S {
    var query: std.ArrayList(u8) = .empty;
    var names = std.mem.tokenizeScalar(u8, "people accepted_terms pictures reset_links browsers agents boards board_codes board_people lists cards card_codes checklists checklist_items links paused_teams comments card_history attachments events event_things unseen oauth_grants", ' ');
    while (names.next()) |name| {
        try query.print(h.a, "SELECT '{s}',count(*) FROM {s}", .{ name, name });
        if (eq(name, "events")) try query.appendSlice(h.a, " WHERE owner_id <> '00000000-0000-0000-0000-000000000000'");
        try query.appendSlice(h.a, ";\n");
    }
    return s.sql(query.items);
}
fn deletedTeam(v: Shared, byAdmin: bool) !void {
    try v.s.inside("heartbeat=1000");
    try v.seats(10);
    const them = try team(v, "yak");
    const before = try counts(v.s);
    const initial = (try stored(v.s.files)).count;
    const left = h.num(try get(v.visitor(), api ++ "/seats"), "left");
    const theirs = try them.all();
    const us = try team(v, secret);
    try v.s.inside("terms=1");
    for ([_]C{ us.owner, us.other }) |cl| try ok(cl, "POST", api ++ "/me/terms", .{ .version = "1" });
    try expect(std.mem.count(u8, (try download(us.other)).get("account.json").?, "\"version\": \"1\"") == 1);
    if (byAdmin) {
        const st = try us.other.follow("");
        defer st.close();
        const who = try command(v.s, &.{ "delete-team", "zebra.bo@example.com" });
        try expect(has(who, us.id("owner")) and std.mem.count(u8, who, "\n  ") == 3);
        _ = try command(v.s, &.{ "pause-team", "zebra.bo@example.com", "" });
        _ = try command(v.s, &.{ "delete-team", us.id("owner"), "--yes" });
        try drain(st);
        try fails(us.other, 401, "GET", boards, null);
        const link = try v.link("Nobody");
        const id = try v.s.sql("SELECT id" ++ pending ++ " AND name='Nobody'");
        _ = try command(v.s, &.{ "delete-team", id, "--yes" });
        try fails(v.visitor(), 404, "GET", path(invites, link, ""), null);
    } else {
        _, const file = try files.upload(us.owner, us.id("card"), "", "gone.txt", "in the trash");
        try ok(us.owner, "DELETE", path(api ++ "/attachments", str(file, "id"), ""), null);
        for ([_]C{ us.other, us.owner }) |cl| try ok(cl, "POST", removeMe, .{ .password = password });
        try fails(us.owner, 401, "GET", boards, null);
    }
    for (0..250) |_| {
        if ((try stored(v.s.files)).count == initial) break;
        h.sleep(20);
    } else return error.FilesLeft;
    try equal(before, try counts(v.s));
    try v.left(10, left);
    try equal(theirs, try them.all());
    if (byAdmin) for ([_]S{ nothing, "nobody@example.com", us.id("person") }) |id| try noTeam(v, id);
}
pub fn TestTheLastOneTakesTheTeam() !void {
    const v = try shared(&.{});
    defer v.stop();
    try deletedTeam(v, false);
}
pub fn TestDeleteATeam() !void {
    const v = try shared(&.{});
    defer v.stop();
    try deletedTeam(v, true);
}
