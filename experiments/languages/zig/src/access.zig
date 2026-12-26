//! The person's account, how they sign in, and the agents and scripts they connect. It decides who
//! a request comes from.
const std = @import("std");
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;
const argon2 = std.crypto.pwhash.argon2;
const base64 = std.base64.url_safe_no_pad;
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const boards = @import("boards.zig");
const R = *rules.Request;
const E = rules.Request.Error;
const Tx = boards.Tx;

pub const session_time = 180 * 86_400;
/// The longest that browsers keep a cookie.
pub const known_time = 400 * 86_400;
const reset_time = 3600;

pub const Skip = struct { hiddenIsLocal: bool = false };
pub const LocalSignIn = enum { ask, skip };
pub const SignInPatch = struct { localSignIn: ?LocalSignIn = null, hiddenIsLocal: ?bool = null };
pub const NewAgent = struct { name: []const u8, readOnly: bool = false };
pub const AgentPatch = struct { name: ?[]const u8 = null, icon: ?[]const u8 = null, readOnly: ?bool = null, paused: ?bool = null };
pub const Added = struct { agent: m.Agent, key: []const u8 };

/// What is kept with a session. One without an owner is only for signing in with a provider.
pub const Session = struct {
    owner: []const u8 = "",
    trip: ?Trip = null,

    pub const Trip = struct { state: []const u8, nonce: []const u8, verifier: []const u8, link: bool, next: []const u8 };
};

pub fn hash(secret: []const u8) [32]u8 {
    var h: [32]u8 = undefined;
    Sha256.hash(secret, &h, .{});
    return h;
}

/// Something nobody can guess, for a link, a cookie, or a key.
pub fn secretText(r: R) E![]const u8 {
    var b: [32]u8 = undefined;
    r.io.randomSecure(&b) catch return r.internal("no secure random numbers", .{});
    return encoded(r, &b);
}

pub fn encoded(r: R, b: []const u8) E![]const u8 {
    return base64.Encoder.encode(try r.a.alloc(u8, base64.Encoder.calcSize(b.len)), b);
}

/// Tells keys apart from what approved agents send. That starts with random letters, so it can start
/// like a key too, but only it has a dot.
pub fn isKey(s: []const u8) bool {
    return std.mem.startsWith(u8, s, "kb_") and std.mem.findScalar(u8, s, '.') == null;
}

test isKey {
    try std.testing.expect(isKey("kb_Zm9v"));
    for ([_][]const u8{ "Zm9v.YmFy", "kb_Zm9v.YmFy", "" }) |s| try std.testing.expect(!isKey(s));
}

pub const Access = struct {
    b: *boards.Boards,
    /// Signs the cookie that tells browsers apart that signed in before.
    browsers: [32]u8,
    /// Two at a time, so a burst of attempts can't take all the memory.
    hashing: Io.Semaphore = .{ .permits = 2 },

    /// A random value of 32 bytes that stays the same for this install.
    pub fn secret(b: *boards.Boards, r: R, name: []const u8) E![32]u8 {
        var fresh: [32]u8 = undefined;
        r.io.randomSecure(&fresh) catch return r.internal("no secure random numbers", .{});
        const kept = try b.write(r, keepSecret, .{ name, @as([]const u8, &fresh) });
        if (kept.len != 32) return r.internal("the secret {s} has {d} bytes", .{ name, kept.len });
        return kept[0..32].*;
    }

    fn keepSecret(t: *Tx, name: []const u8, fresh: []const u8) E![]const u8 {
        return store.secret(t.c, t.r, name, fresh);
    }

    // Passwords

    // OWASP's recommended minimum: strong, and light enough for a small server.
    const params: argon2.Params = .{ .t = 2, .m = 19 * 1024, .p = 1 };
    const min_password = 10;

    fn hashPassword(x: *Access, r: R, password: []const u8) E![]const u8 {
        if ((std.unicode.utf8CountCodepoints(password) catch 0) < min_password) return r.fail(422, "Use at least {d} characters for the password.", .{min_password});
        if (password.len > 1000) return r.fail(422, "That password is too long.", .{});
        x.hashing.waitUncancelable(r.io);
        defer x.hashing.post(r.io);
        return argon2.strHash(password, .{ .allocator = x.b.db.gpa, .params = params }, try r.a.alloc(u8, 256), r.io) catch |e| r.internal("hashing a password: {t}", .{e});
    }

    fn checkPassword(x: *Access, r: R, password: []const u8, kept: []const u8) E!bool {
        if (password.len > 1000) return false;
        x.hashing.waitUncancelable(r.io);
        defer x.hashing.post(r.io);
        argon2.strVerify(kept, password, .{ .allocator = x.b.db.gpa }, r.io) catch |e| switch (e) {
            error.PasswordVerificationFailed => return false,
            else => return r.internal("checking a password: {t}", .{e}),
        };
        return true;
    }

    // The account

    pub fn account(x: *Access, r: R) E!?store.Account {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.account(c, r);
    }

    const set_up = "This install is already set up. Open it again.";

    /// Makes the first account, and returns its owner. After that, sign-up is closed.
    pub fn create(x: *Access, r: R, email: []const u8, password: []const u8) E!m.Id {
        if (try x.account(r) != null) return r.fail(409, set_up, .{});
        const a: store.Account = .{ .owner = try r.newId(), .email = try cleanEmail(r, email), .password_hash = try x.hashPassword(r, password), .local_sign_in = "unset" };
        try x.b.write(r, insert, .{a});
        return a.owner;
    }

    /// Turns sign-in off on the local network, without a way to sign in from a public one. The
    /// caller makes sure that this comes from the local network.
    pub fn skip(x: *Access, r: R, hidden: bool) E!void {
        return x.b.write(r, insert, .{store.Account{ .owner = try r.newId(), .local_sign_in = "skip", .hidden_is_local = hidden }});
    }

    fn insert(t: *Tx, a: store.Account) E!void {
        if (try store.account(t.c, t.r) != null) return t.r.fail(409, set_up, .{});
        try store.insertAccount(t.c, t.r, a);
    }

    /// The account, to change it in this transaction.
    fn open(t: *Tx) E!store.Account {
        const a = try store.account(t.c, t.r) orelse return t.r.fail(404, "That account doesn’t exist.", .{});
        t.actor.owner = a.owner;
        return a;
    }

    fn save(t: *Tx, a: store.Account) E!void {
        if (!a.canSignIn() and !a.skips()) return t.r.fail(422, "Nobody could get in any more. Add an email and password first.", .{});
        try store.updateAccount(t.c, t.r, a);
        t.recheck = true;
    }

    /// Gives an install without one an email and password.
    pub fn addPassword(x: *Access, r: R, email: []const u8, password: []const u8) E!m.Id {
        const clean = try cleanEmail(r, email);
        return x.b.write(r, putPassword, .{ clean, try x.hashPassword(r, password) });
    }

    fn putPassword(t: *Tx, email: []const u8, hashed: []const u8) E!m.Id {
        var a = try open(t);
        if (a.password_hash.len > 0) return t.r.fail(409, "There is already an email and password. Sign in with them.", .{});
        a.email = email;
        a.password_hash = hashed;
        try save(t, a);
        return a.owner;
    }

    /// The owner, when the email and password are the account's.
    pub fn signIn(x: *Access, r: R, email: []const u8, password: []const u8) E!m.Id {
        const a = try x.account(r) orelse return r.fail(404, "That account doesn’t exist.", .{});
        if (a.password_hash.len == 0) return r.fail(401, "This install has no password yet.", .{});
        const right = try x.checkPassword(r, password, a.password_hash);
        if (!try sameEmail(r, email, a.email) or !right) return r.fail(401, "That email and password don’t match.", .{});
        return a.owner;
    }

    pub fn setSignIn(t: *Tx, p: SignInPatch) E!void {
        var a = try open(t);
        if (p.localSignIn) |v| a.local_sign_in = @tagName(v);
        if (p.hiddenIsLocal) |v| {
            if (a.hidden_is_local and !v and !a.canSignIn()) return t.r.fail(422, "You might not get in any more. Add an email and password first.", .{});
            a.hidden_is_local = v;
        }
        try save(t, a);
    }

    /// Also signs out every browser, and pauses some agents and scripts with it, or changes nothing at all.
    pub fn changePassword(x: *Access, r: R, current: []const u8, next: []const u8, pause_these: []const m.Id) E!void {
        const a = try x.account(r) orelse return r.fail(404, "That account doesn’t exist.", .{});
        if (a.password_hash.len == 0) return r.fail(422, "There is no password yet.", .{});
        if (!try x.checkPassword(r, current, a.password_hash)) return r.fail(422, "The current password isn’t right.", .{});
        return x.b.write(r, putChanged, .{ try x.hashPassword(r, next), pause_these });
    }

    fn putChanged(t: *Tx, hashed: []const u8, these: []const m.Id) E!void {
        var a = try open(t);
        const all = try store.agents(t.c, t.r, a.owner);
        const picked = try t.r.a.alloc(m.Agent, these.len);
        for (these, picked) |id, *p| p.* = all[try find(t.r, all, id)];
        try pause(t, picked);
        a.password_hash = hashed;
        try endAll(t, a);
    }

    fn endAll(t: *Tx, a: store.Account) E!void {
        try store.deleteResetLinks(t.c, t.r);
        try store.endSessions(t.c, t.r);
        try save(t, a);
    }

    /// A link that sets a new password, for an hour.
    pub fn resetLink(x: *Access, r: R, url: []const u8) E![]const u8 {
        const token = try secretText(r);
        try x.b.write(r, keepLink, .{@as([]const u8, &hash(token))});
        // After the #, so it stays out of server and proxy logs.
        return r.print("{s}/reset#{s}", .{ url, token });
    }

    fn keepLink(t: *Tx, hashed: []const u8) E!void {
        _ = try open(t);
        const now = t.r.now();
        try store.addResetLink(t.c, t.r, hashed, .{ .us = now.us + reset_time * 1_000_000 }, now);
    }

    /// Sets a new password with the secret from a reset link. An install without an email needs one too.
    pub fn reset(x: *Access, r: R, token: []const u8, email: []const u8, password: []const u8, pause_all: bool) E!void {
        const hashed = try x.hashPassword(r, password);
        return x.b.write(r, putReset, .{ token, email, hashed, pause_all });
    }

    fn putReset(t: *Tx, token: []const u8, email: []const u8, hashed: []const u8, pause_all: bool) E!void {
        var a = try open(t);
        if (!try store.hasResetLink(t.c, t.r, &hash(token), t.r.now())) return t.r.fail(422, "This link has expired or was already used. Ask for a new one.", .{});
        if (a.email.len == 0) a.email = try cleanEmail(t.r, email);
        if (pause_all) try pause(t, try store.agents(t.c, t.r, a.owner));
        a.password_hash = hashed;
        try endAll(t, a);
    }

    // Signing in with a provider

    pub fn link(t: *Tx, issuer: []const u8, subject: []const u8) E!m.Id {
        var a = try open(t);
        a.oidc_issuer = issuer;
        a.oidc_subject = subject;
        try save(t, a);
        return a.owner;
    }

    /// Also signs out every browser. Returns the owner when there is still a way to sign in.
    pub fn unlink(t: *Tx) E!?m.Id {
        var a = try open(t);
        a.oidc_issuer = "";
        a.oidc_subject = "";
        try store.endSessions(t.c, t.r);
        try save(t, a);
        return if (a.canSignIn()) a.owner else null;
    }

    /// The owner, when this sign-in was linked to the account. A matching email is never enough.
    pub fn linked(x: *Access, r: R, issuer: []const u8, subject: []const u8) E!m.Id {
        const a = try x.account(r) orelse return r.fail(404, "That account doesn’t exist.", .{});
        if (subject.len == 0 or !eql(u8, a.oidc_issuer, issuer) or !eql(u8, a.oidc_subject, subject)) return r.fail(401, "That sign-in isn’t linked to this app.", .{});
        return a.owner;
    }

    // Browser sessions

    fn sessionKey(b: *[43]u8, token: []const u8) []const u8 {
        return base64.Encoder.encode(b, &hash(token));
    }

    pub fn session(x: *Access, r: R, token: []const u8) E!?Session {
        var b: [43]u8 = undefined;
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        const data = try store.session(c, r, sessionKey(&b, token)) orelse return null;
        // Sessions of the Go server have another form. People sign in once more after switching.
        return std.json.parseFromSliceLeaky(Session, r.a, data.bytes, .{ .ignore_unknown_fields = true }) catch null;
    }

    /// Starts a session in place of an earlier one, and returns what the browser gets to keep.
    pub fn startSession(x: *Access, r: R, before: []const u8, s: Session) E![]const u8 {
        const token = try secretText(r);
        try x.b.write(r, replaceSession, .{ before, token, s });
        return token;
    }

    fn replaceSession(t: *Tx, before: []const u8, token: []const u8, s: Session) E!void {
        const r = t.r;
        if (before.len > 0) try endSession(t, before);
        var b: [43]u8 = undefined;
        const data = try rules.json(r.a, s);
        // Signing in with a provider takes minutes, not months.
        const lasts: i64 = if (s.owner.len > 0) session_time else 3600;
        try store.saveSession(t.c, r, sessionKey(&b, token), data, .{ .us = r.now().us + lasts * 1_000_000 });
    }

    /// Keeps what a visit to a provider needs with a session, or removes it.
    pub fn keepTrip(t: *Tx, token: []const u8, trip: ?Session.Trip) E!void {
        var b: [43]u8 = undefined;
        const key = sessionKey(&b, token);
        const data = try store.session(t.c, t.r, key) orelse return;
        var s = std.json.parseFromSliceLeaky(Session, t.r.a, data.bytes, .{ .ignore_unknown_fields = true }) catch return;
        s.trip = trip;
        try store.updateSession(t.c, t.r, key, try rules.json(t.r.a, s));
    }

    pub fn endSession(t: *Tx, token: []const u8) E!void {
        var b: [43]u8 = undefined;
        if (try store.deleteSession(t.c, t.r, sessionKey(&b, token)) > 0) t.recheck = true;
    }

    // Browsers that signed in before keep a cookie that says so. It gives no access. Their requests
    // and attempts are counted on their own instead of by address.

    fn signed(x: *Access, id: []const u8) [43]u8 {
        var mac: [32]u8 = undefined;
        Hmac.create(&mac, id, &x.browsers);
        var b: [43]u8 = undefined;
        _ = base64.Encoder.encode(&b, &mac);
        return b;
    }

    pub fn knownBrowser(x: *Access, cookie: []const u8) ?[]const u8 {
        const dot = std.mem.findScalar(u8, cookie, '.') orelse return null;
        if (cookie.len - dot - 1 != 43) return null;
        return if (std.crypto.timing_safe.eql([43]u8, cookie[dot + 1 ..][0..43].*, x.signed(cookie[0..dot]))) cookie[0..dot] else null;
    }

    pub fn newBrowser(x: *Access, r: R) E![]const u8 {
        const id = try secretText(r);
        return r.print("{s}.{s}", .{ id, &x.signed(id) });
    }

    // Agents and scripts

    const disconnected = "That agent or script isn’t connected.";

    fn find(r: R, all: []const m.Agent, id: []const u8) E!usize {
        const clean = try rules.clean(r.a, id);
        for (all, 0..) |g, i| if (eql(u8, g.id, clean)) return i;
        return r.fail(404, disconnected, .{});
    }

    fn cleanName(r: R, name: []const u8) E![]const u8 {
        const out = try rules.joined(r.a, name);
        if (out.len == 0) return r.fail(422, "Give the agent or script a name.", .{});
        try r.length("The name", out, 80);
        return out;
    }

    fn free(r: R, all: []const m.Agent, name: []const u8, except: ?usize) E!void {
        const small = try rules.lower(r.a, name);
        for (all, 0..) |g, i| {
            if (i != except and eql(u8, try rules.lower(r.a, g.name), small)) return r.fail(409, "That name is taken. Choose another one.", .{});
        }
    }

    const colors = [_][]const u8{ "blue", "amber", "green", "rose", "violet", "teal", "orange", "lime" };

    /// The first of the colors that the fewest agents have.
    fn nextColor(all: []const m.Agent) []const u8 {
        var best: usize = 0;
        var fewest: usize = std.math.maxInt(usize);
        for (colors, 0..) |color, i| {
            var n: usize = 0;
            for (all) |g| n += @intFromBool(eql(u8, g.color, color));
            if (n < fewest) best, fewest = .{ i, n };
        }
        return colors[best];
    }

    /// Connects an agent or script, and returns its key, which is not kept.
    pub fn addAgent(t: *Tx, n: NewAgent) E!Added {
        const r = t.r;
        const name = try cleanName(r, n.name);
        var raw: [30]u8 = undefined;
        r.io.randomSecure(&raw) catch return r.internal("no secure random numbers", .{});
        const key = try r.print("kb_{s}", .{try encoded(r, &raw)});
        const g = try connect(t, .{ .name = name, .icon = try iconOfName(r, name), .kind = "key", .keyEnding = key[key.len - 4 ..], .readOnly = n.readOnly }, &hash(key));
        return .{ .agent = g, .key = key };
    }

    pub const New = struct { name: []const u8, icon: ?[]const u8, kind: []const u8, keyEnding: ?[]const u8, readOnly: bool };

    /// Connects one that was approved in the browser. The app is what it calls itself.
    pub fn approveAgent(t: *Tx, name: []const u8, app: []const u8, read_only: bool) E!m.Agent {
        return connect(t, .{ .name = try cleanName(t.r, name), .icon = try iconOf(t.r, app), .kind = "approved", .keyEnding = null, .readOnly = read_only }, null);
    }

    fn connect(t: *Tx, n: New, key_hash: ?[]const u8) E!m.Agent {
        const all = try store.agents(t.c, t.r, t.actor.owner);
        try free(t.r, all, n.name, null);
        const g: m.Agent = .{ .id = try t.r.newId(), .name = n.name, .color = nextColor(all), .icon = n.icon, .kind = n.kind, .keyEnding = n.keyEnding, .createdAt = t.r.now(), .readOnly = n.readOnly, .paused = false };
        try store.insertAgent(t.c, t.r, t.actor.owner, g, key_hash);
        var w = t.begin("agent.connected");
        try w.set("agent", g.id, g);
        try w.save();
        return g;
    }

    pub fn changeAgent(t: *Tx, id: []const u8, p: AgentPatch) E!m.Agent {
        const r = t.r;
        const all = try store.agents(t.c, r, t.actor.owner);
        const i = try find(r, all, id);
        var g = all[i];
        if (p.name) |name| {
            g.name = try cleanName(r, name);
            try free(r, all, g.name, i);
        }
        if (p.icon) |icon| {
            for (icons) |x| {
                if (eql(u8, x, icon)) break;
            } else return r.fail(422, "There is no such icon.", .{});
            g.icon = icon;
            try store.setCommentIcons(t.c, r, g.id, icon);
        }
        if (p.readOnly) |v| g.readOnly = v;
        if (p.paused) |v| g.paused = v;
        try saveAgents(t, &.{g});
        return g;
    }

    fn saveAgents(t: *Tx, all: []const m.Agent) E!void {
        if (all.len == 0) return;
        var w = t.begin("agent.changed");
        for (all) |g| {
            try store.updateAgent(t.c, t.r, g);
            try w.set("agent", g.id, g);
        }
        try w.save();
        t.recheck = true;
    }

    /// It is always the person who does this.
    fn pause(t: *Tx, all: []const m.Agent) E!void {
        var changed: std.ArrayList(m.Agent) = .empty;
        for (all) |g| if (!g.paused) {
            var x = g;
            x.paused = true;
            try changed.append(t.r.a, x);
        };
        try saveAgents(t, changed.items);
    }

    /// Removes an agent's access at once. What it did stays.
    pub fn disconnect(t: *Tx, id: []const u8) E!void {
        const clean = try rules.clean(t.r.a, id);
        if (try store.deleteAgent(t.c, t.r, t.actor.owner, clean) == 0) return t.r.fail(404, disconnected, .{});
        var w = t.begin("agent.disconnected");
        try w.gone("agent", clean);
        try w.save();
        t.recheck = true;
    }

    /// Notes which app an agent is, when it says so and nothing is known yet.
    pub fn meet(x: *Access, r: R, a: boards.Actor, app: []const u8) E!void {
        if (!a.automated() or a.icon != null) return;
        const icon = try iconOf(r, app) orelse return;
        _ = try x.b.change(r, a, "", putIcon, .{icon});
    }

    fn putIcon(t: *Tx, icon: []const u8) E!void {
        const all = try store.agents(t.c, t.r, t.actor.owner);
        var g = all[try find(t.r, all, t.actor.agent.?)];
        if (g.icon != null) return;
        g.icon = icon;
        t.actor.icon = icon;
        try store.setCommentIcons(t.c, t.r, g.id, icon);
        try saveAgents(t, &.{g});
    }

    // Who a key belongs to

    pub fn checkKey(x: *Access, r: R, key: []const u8) E!boards.Actor {
        const found = found: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :found try store.agentByKey(c, r, &hash(key));
        };
        return x.active(r, found);
    }

    /// For an agent whose token was found to be good.
    pub fn checkAgent(x: *Access, r: R, id: m.Id) E!boards.Actor {
        const found = found: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :found try store.agent(c, r, id);
        };
        return x.active(r, found);
    }

    fn active(x: *Access, r: R, found: ?store.Known) E!boards.Actor {
        const k = found orelse return r.fail(401, "This key doesn’t work. It may have been disconnected.", .{});
        const g = k.agent;
        // Not a sign-in problem: one that is told to sign in again would lose what it has.
        if (g.paused) return r.fail(403, "The owner has paused your access. Only they can resume it, in Settings, under “Agents and scripts”.", .{});
        const now = r.now();
        if (g.lastActiveAt == null or now.us - g.lastActiveAt.?.us > 60_000_000) try x.b.write(r, touch, .{ g.id, now });
        return .{ .owner = k.owner, .agent = g.id, .name = g.name, .color = g.color, .icon = g.icon, .read_only = g.readOnly };
    }

    fn touch(t: *Tx, id: m.Id, now: m.Time) E!void {
        try store.touchAgent(t.c, t.r, id, now);
    }
};

// Email addresses

fn sameEmail(r: R, given: []const u8, kept: []const u8) E!bool {
    return eql(u8, try rules.lower(r.a, rules.trim(given)), try rules.lower(r.a, kept));
}

fn cleanEmail(r: R, given: []const u8) E![]const u8 {
    const e = rules.trim(given);
    const at = std.mem.findScalarLast(u8, e, '@') orelse 0;
    if (e.len > 254 or !dotted(e[0..at]) or !dotted(e[@min(at + 1, e.len)..])) return r.fail(422, "Enter a valid email address.", .{});
    return e;
}

/// Words of the characters that an address can have without quotes, with dots in between.
fn dotted(s: []const u8) bool {
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |word| {
        if (word.len == 0) return false;
        for (word) |c| if (!std.ascii.isAlphanumeric(c) and c < 0x80 and std.mem.findScalar(u8, "!#$%&'*+-/=?^_`{|}~", c) == null) return false;
    }
    return std.unicode.utf8ValidateSlice(s);
}

// Icons

/// What an agent can have: its first letter, the app it is, or a picture for something else.
const icons = [_][]const u8{
    "letter", "claude", "codex",    "gemini", "grok", "cursor", "opencode", "pi",  "copilot", "robot",    "terminal",
    "code",   "clock",  "server",   "database", "home", "mail",   "wrench",   "bug", "rocket",  "sparkles",
};

fn wordsOf(r: R, name: []const u8) E![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const small = try rules.lower(r.a, name);
    var start: usize = 0;
    for (0..small.len + 1) |i| {
        if (i < small.len and (std.ascii.isAlphanumeric(small[i]) or small[i] >= 0x80)) continue;
        if (i > start) try out.append(r.a, small[start..i]);
        start = i + 1;
    }
    return out.items;
}

fn has(words: []const []const u8, word: []const u8) bool {
    for (words) |w| if (eql(u8, w, word)) return true;
    return false;
}

/// Which app something is, from what it calls itself, such as "codex-mcp-client".
fn iconOf(r: R, name: []const u8) E!?[]const u8 {
    const words = try wordsOf(r, name);
    for ([_][]const u8{ "codex", "claude", "gemini", "grok", "cursor", "opencode", "copilot" }) |app| if (has(words, app)) return app;
    if (has(words, "vscode") or std.mem.find(u8, try std.mem.join(r.a, " ", words), "visual studio code") != null) return "copilot";
    return if (words.len > 0 and eql(u8, words[0], "pi")) "pi" else null;
}

/// For a name that a person gave. "Claude Code" is that app, but "Pi backups" may well run on a
/// Raspberry Pi, so every word has to fit.
fn iconOfName(r: R, name: []const u8) E!?[]const u8 {
    const fits = [_][]const u8{ "agent", "build", "claude", "cli", "code", "codex", "copilot", "cursor", "desktop", "gemini", "github", "grok", "opencode", "pi", "studio", "visual", "vs", "vscode" };
    for (try wordsOf(r, name)) |w| if (!has(&fits, w)) return null;
    return iconOf(r, name);
}

test "emails and icons" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r: rules.Request = .{ .io = std.testing.io, .a = arena.allocator() };
    try std.testing.expectEqualStrings("Sam@example.com", try cleanEmail(&r, " Sam@example.com "));
    for ([_][]const u8{ "nope", "@example.com", "sam@", "a b@example.com", "sam@example..com", "Sam <sam@example.com>", "" }) |bad| try std.testing.expectError(error.Known, cleanEmail(&r, bad));
    try std.testing.expectEqualStrings("codex", (try iconOf(&r, "codex-mcp-client")).?);
    try std.testing.expectEqualStrings("copilot", (try iconOf(&r, "Visual Studio Code")).?);
    try std.testing.expectEqualStrings("claude", (try iconOfName(&r, "Claude Code")).?);
    try std.testing.expectEqual(null, try iconOfName(&r, "Pi backups"));
}
