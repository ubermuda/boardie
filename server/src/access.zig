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
const gob = @import("passes").gob;
const boards = @import("boards.zig");
const browsers = @import("browsers.zig");
const mail = @import("mail.zig");
const oidc = @import("oidc.zig");
const Config = @import("config.zig").Config;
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

/// What is kept with a session. One without a person is for signing in with a provider, or only
/// remembers the browser.
pub const Session = struct {
    person: []const u8 = "",
    round: i64 = 0,
    trip: ?Trip = null,
    /// What the browser goes by, also after somebody else was picked in it.
    browser: []const u8 = "",

    /// Signing in with a provider takes minutes, not months.
    pub fn lasts(s: Session) u32 {
        return if (s.person.len > 0 or s.browser.len > 0) session_time else 3600;
    }

    pub const Trip = struct { state: []const u8, nonce: []const u8, verifier: []const u8, link: bool, next: []const u8, invite: []const u8 = "", name: []const u8 = "", color: []const u8 = "", terms: []const u8 = "" };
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

const most_wrong = 100;

/// Counts something for each email address, such as wrong passwords, wherever they come from. Many
/// computers together could try far more than each of them alone.
pub const Tally = struct {
    /// After how many seconds it starts again.
    every: i64,
    since: i64 = 0,
    all: std.AutoHashMapUnmanaged([32]u8, i32) = .empty,
    lock: Io.Mutex = .init,

    fn key(r: R, email: []const u8) E![32]u8 {
        return hash(try rules.lower(r.a, rules.trim(email)));
    }

    /// Adds some, and returns how many there are.
    pub fn count(w: *Tally, gpa: std.mem.Allocator, r: R, email: []const u8, by: i32) E!i32 {
        const k = try key(r, email);
        const now = Io.Clock.awake.now(r.io).toSeconds();
        w.lock.lockUncancelable(r.io);
        defer w.lock.unlock(r.io);
        if (now - w.since > w.every) {
            w.since = now;
            w.all.clearAndFree(gpa);
        }
        if (by == 0) return w.all.get(k) orelse 0;
        const n = try w.all.getOrPutValue(gpa, k, 0);
        n.value_ptr.* += by;
        return n.value_ptr.*;
    }

    fn forget(w: *Tally, r: R, email: []const u8) void {
        const k = key(r, email) catch return;
        w.lock.lockUncancelable(r.io);
        defer w.lock.unlock(r.io);
        _ = w.all.remove(k);
    }
};

/// Has a say in who can be invited. Without one, the owner of a team invites as many people as they like.
/// Everybody with an invite gets in.
pub const Door = struct {
    of: *const anyopaque,
    /// Refuses when there is no room for somebody who is invited with the rest of the transaction. They keep
    /// their place as long as the invite works.
    take: *const fn (*Tx) E!void,
    /// Whether everybody on a team can invite people, and not only its owner.
    invites: bool,
    /// Refuses somebody who invited this many and can't invite another.
    left: *const fn (*const anyopaque, R, usize) E!void,
    /// Hears that somebody signs in with an address from now on.
    came: *const fn (*Tx, []const u8) E!void,
    /// For after a whole team is gone, with the rest of the transaction.
    team_left: *const fn (*Tx) E!void,
};

pub const Access = struct {
    b: *boards.Boards,
    /// Signs the cookie that tells browsers apart that signed in before.
    cookies: [32]u8,
    /// The OpenID Connect provider that is set up, if any.
    issuer: []const u8,
    /// Whether several teams share the install, each with its own owner. See ADR-019.
    teams: bool,
    door: ?Door = null,
    /// What people agree to before they come in, if there is anything.
    terms: ?Config.Terms = null,
    /// Wrong passwords for each email address.
    wrong: Tally = .{ .every = 60 * 60 },
    /// Wrong codes and emails to confirm an address, for each team, so that nobody can stop another team from
    /// using an address.
    wrong_codes: Tally = .{ .every = 24 * 60 * 60 },
    mails: Tally = .{ .every = 24 * 60 * 60 },
    /// What the codes are made with, when there are several teams.
    codes: [32]u8 = undefined,
    mailer: ?*const mail.Mailer = null,
    /// Two at a time, so a burst of attempts can't take all the memory.
    hashing: Io.Semaphore = .{ .permits = 2 },
    /// Strangers only get one of the two, and not all of them can wait, so that a crowd of them can't keep
    /// out whoever has signed in before.
    strangers: Io.Semaphore = .{ .permits = 1 },
    line: std.atomic.Value(u32) = .init(0),
    /// The hash of a password that nobody knows.
    nobodys: ?[]const u8 = null,
    making: Io.Mutex = .init,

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

    /// Waits until a password can be hashed. How often somebody can try who signed in before is counted by
    /// person, so they always get to wait.
    fn queue(x: *Access, r: R) E!void {
        if (r.familiar.len == 0) {
            defer _ = x.line.fetchSub(1, .acq_rel);
            // They take about a second on a small server.
            if (x.line.fetchAdd(1, .acq_rel) >= 25) return r.fail(429, "Too many people are signing in right now. Try again in a moment.", .{});
            x.strangers.waitUncancelable(r.io);
        }
        x.hashing.waitUncancelable(r.io);
    }

    fn done(x: *Access, r: R) void {
        x.hashing.post(r.io);
        if (r.familiar.len == 0) x.strangers.post(r.io);
    }

    fn hashPassword(x: *Access, r: R, password: []const u8) E![]const u8 {
        if ((std.unicode.utf8CountCodepoints(password) catch 0) < min_password) return r.fail(422, "Use at least {d} characters for the password.", .{min_password});
        if (password.len > 1000) return r.fail(422, "That password is too long.", .{});
        try x.queue(r);
        defer x.done(r);
        return argon2.strHash(password, .{ .allocator = x.b.db.gpa, .params = params }, try r.a.alloc(u8, 256), r.io) catch |e| r.internal("hashing a password: {t}", .{e});
    }

    fn checkPassword(x: *Access, r: R, password: []const u8, kept: []const u8) E!bool {
        if (password.len > 1000) return false;
        try x.queue(r);
        defer x.done(r);
        argon2.strVerify(kept, password, .{ .allocator = x.b.db.gpa }, r.io) catch |e| switch (e) {
            error.PasswordVerificationFailed => return false,
            else => return r.internal("checking a password: {t}", .{e}),
        };
        return true;
    }

    // The install

    /// Nothing until the install is set up. With several teams it is the same for all of them: nobody owns
    /// the install, and everybody signs in.
    pub fn account(x: *Access, r: R) E!?store.Account {
        if (x.teams) return .{ .owner = "", .local_sign_in = "ask" };
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.account(c, r);
    }

    /// Says what is wrong when the database was filled with the other choice for several teams. People would be
    /// mixed up otherwise, or nobody could get in.
    pub fn misfit(x: *Access, r: R) E!?[]const u8 {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        if (x.teams) return if (try store.account(c, r) != null) "this database already belongs to one owner, so BOARDIE_TEAMS can't be used with it: start with an empty one" else null;
        return if (try store.hasTeams(c, r)) "this database is for several teams, so BOARDIE_TEAMS has to be true" else null;
    }

    const set_up = "This install is already set up. Open it again.";

    /// Sets up an install where everyone signs in. After that, sign-up is closed.
    pub fn create(x: *Access, r: R, email: []const u8, password: []const u8) E!store.Person {
        if (try x.account(r) != null) return r.fail(409, set_up, .{});
        const clean = try cleanEmail(r, email);
        return x.b.write(r, setUp, .{ "unset", false, clean, try x.hashPassword(r, password) });
    }

    /// Turns sign-in off on the local network, without a way to sign in from a public one. The
    /// caller makes sure that this comes from the local network.
    pub fn skip(x: *Access, r: R, hidden: bool) E!store.Person {
        if (try x.account(r) != null) return r.fail(409, set_up, .{});
        return x.b.write(r, setUp, .{ "skip", hidden, "", "" });
    }

    fn setUp(t: *Tx, local: []const u8, hidden: bool, email: []const u8, hashed: []const u8) E!store.Person {
        if (try store.account(t.c, t.r) != null) return t.r.fail(409, set_up, .{});
        const id = try t.r.newId();
        try store.insertAccount(t.c, t.r, .{ .owner = id, .local_sign_in = local, .hidden_is_local = hidden });
        // This is how the owner appears until they have said what their name is.
        const p: store.Person = .{ .ref = .{ .id = id, .name = "Owner", .color = person_colors[0] }, .owner = id, .named = false, .email = email, .password_hash = hashed, .created_at = t.r.now() };
        try store.insertPerson(t.c, t.r, p, null);
        return p;
    }

    /// The account, to change who is there with the actor in this transaction. There are only people without
    /// one when there are several teams.
    pub fn open(t: *Tx) E!store.Account {
        return try store.account(t.c, t.r) orelse .{ .owner = t.actor.owner, .local_sign_in = "ask" };
    }

    fn canGetIn(r: R, a: store.Account, p: store.Person) E!void {
        if (!p.canSignIn() and !p.invited() and !a.skips()) return r.fail(422, "You couldn’t get in any more. Add an email and password first.", .{});
    }

    const everybody_signs_in = "Everybody signs in here, on every network.";

    pub fn setSignIn(t: *Tx, p: SignInPatch) E!void {
        var a = try store.account(t.c, t.r) orelse return t.r.fail(403, everybody_signs_in, .{});
        const owner = try store.thePerson(t.c, t.r, a.owner);
        if (p.localSignIn) |v| a.local_sign_in = @tagName(v);
        if (p.hiddenIsLocal) |v| {
            if (a.hidden_is_local and !v and !owner.canSignIn()) return t.r.fail(422, "You might not get in any more. Add an email and password first.", .{});
            a.hidden_is_local = v;
        }
        try canGetIn(t.r, a, owner);
        try store.updateAccount(t.c, t.r, a);
        t.recheck = true;
    }

    // People

    /// What people can pick. The web app has a light and a dark version of each.
    pub const person_colors = [_][]const u8{ "blue", "rose", "green", "violet", "teal", "orange", "amber", "lime" };
    pub const PersonColor = enum { blue, rose, green, violet, teal, orange, amber, lime };
    pub const Face = struct { name: []const u8, color: ?PersonColor = null };
    pub const FacePatch = struct { name: ?[]const u8 = null, color: ?PersonColor = null, recap: ?bool = null };

    /// Everyone who uses the install, or is in one team.
    pub fn people(x: *Access, r: R, owner: m.Id) E![]store.Person {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.people(c, r, owner);
    }

    /// Finds people in every team, so the ID has to come from a session or an actor, not from a request.
    pub fn person(x: *Access, r: R, id: m.Id) E!store.Person {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.thePerson(c, r, id);
    }

    /// Saves a change to somebody, and returns what they are then.
    fn save(t: *Tx, a: store.Account, p: store.Person) E!store.Person {
        // Until now anybody could pick them, and connect something that keeps its access.
        if (p.canSignIn() and !(try store.thePerson(t.c, t.r, p.ref.id)).canSignIn()) {
            try pause(t, try store.pickedAgents(t.c, t.r, p.ref.id));
            // A link they didn't use would replace how they sign in now.
            try store.setInvite(t.c, t.r, p.ref.id, null, null, "");
        }
        try canGetIn(t.r, a, p);
        store.updatePerson(t.c, t.r, p) catch |e| {
            return if (e == error.Known and t.r.status == 409) t.r.fail(409, "Somebody else here already uses that to sign in.", .{}) else e;
        };
        t.recheck = true;
        return store.thePerson(t.c, t.r, p.ref.id);
    }

    /// Who the actor is, to change that.
    fn myself(t: *Tx) E!store.Person {
        if (t.actor.automated()) return t.r.fail(403, "Only a person can do this.", .{});
        return stillHere(t);
    }

    /// Who the actor is, unless their sessions ended while the request was under way.
    fn stillHere(t: *Tx) E!store.Person {
        const p = try store.thePerson(t.c, t.r, t.actor.person);
        return if (browsers.ended(t.r, p)) t.r.fail(401, "Sign in first.", .{}) else p;
    }

    /// What one of an owner's people will look like: a name that nobody else there has, and a color.
    fn cleanFace(t: *Tx, owner: m.Id, f: Face, id: m.Id) E!m.PersonRef {
        const r = t.r;
        const name = try rules.joined(r.a, f.name);
        if (name.len == 0) return r.fail(422, "Enter a name.", .{});
        try nameFits(r, name, 40);
        const small = try rules.lower(r.a, name);
        var others: std.ArrayList([]const u8) = .empty;
        for (try store.people(t.c, r, owner)) |p| {
            if (eql(u8, p.ref.id, id)) continue;
            try others.append(r.a, p.ref.color);
            if (eql(u8, try rules.lower(r.a, p.ref.name), small)) return r.fail(409, "There is already somebody called {s} here. Choose another name.", .{p.ref.name});
        }
        return .{ .id = id, .name = name, .color = if (f.color) |x| @tagName(x) else rarest(&person_colors, others.items) };
    }

    /// Tells everyone about a person.
    fn tellOf(t: *Tx, event: []const u8, ref: m.PersonRef) E!void {
        var w = t.begin(event);
        w.always = !eql(u8, event, "person.added");
        try w.set("person", ref.id, ref);
        try w.save();
    }

    /// Adds somebody new on the local network. The caller makes sure that people can come in from there
    /// without signing in.
    pub fn addMyself(t: *Tx, f: Face) E!store.Person {
        const a = try store.account(t.c, t.r) orelse return t.r.fail(403, "Only somebody with an invite can come in here.", .{});
        const p: store.Person = .{ .ref = try cleanFace(t, a.owner, f, try t.r.newId()), .owner = a.owner, .created_at = t.r.now() };
        try store.insertPerson(t.c, t.r, p, null);
        t.actor = .of(p);
        try tellOf(t, "person.added", p.ref);
        return p;
    }

    /// The person that somebody on the local network says they are. Whoever can sign in has to enter
    /// their password. The caller makes sure that people can pick from there.
    pub fn pick(x: *Access, r: R, id: m.Id, password: []const u8) E!store.Person {
        const p = try x.person(r, try rules.clean(r.a, id));
        if (p.invited()) return r.fail(404, "That person doesn’t exist.", .{});
        if (!p.canSignIn()) return p;
        if (p.password_hash.len == 0) return r.fail(401, "{s} has no password here. Sign in the other way.", .{p.ref.name});
        if (!try x.checkPassword(r, password, p.password_hash)) return r.fail(401, "That password isn’t right.", .{});
        return p;
    }

    /// Changes how others see the actor.
    pub fn changeMe(t: *Tx, f: FacePatch) E!m.PersonRef {
        const a = try open(t);
        var p = try myself(t);
        const was = p.ref;
        const color = f.color orelse std.meta.stringToEnum(PersonColor, was.color);
        p.ref = try cleanFace(t, p.owner, .{ .name = f.name orelse was.name, .color = color }, was.id);
        p.ref.picture = was.picture;
        if (!p.named and f.name != null) {
            p.named = true;
            // The first to say it is the owner, as during setup, unless somebody already was. After an
            // update from a version without people, there is no other way to tell.
            try browsers.claim(t, p);
        }
        if (f.recap) |recap| p.quiet = !recap;
        return tellIfNew(t, a, p, was);
    }

    fn tellIfNew(t: *Tx, a: store.Account, p: store.Person, was: m.PersonRef) E!m.PersonRef {
        const is = (try save(t, a, p)).ref;
        t.actor = .of(p);
        if (!eql(u8, is.name, was.name) or !eql(u8, is.color, was.color) or !eql(u8, is.picture orelse "", was.picture orelse "")) try tellOf(t, "person.changed", is);
        return is;
    }

    /// Gives the actor a picture, or none. The caller makes it small.
    pub fn setPicture(t: *Tx, data: ?[]const u8) E!m.PersonRef {
        const a = try open(t);
        var p = try myself(t);
        const was = p.ref;
        // It is part of the address, so it is new each time.
        p.ref.picture = if (data != null) (try secretText(t.r))[0..12] else null;
        try store.setPicture(t.c, t.r, was.id, data);
        return tellIfNew(t, a, p, was);
    }

    pub fn picture(x: *Access, r: R, owner: m.Id, id: m.Id) E![]const u8 {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.picture(c, r, owner, try rules.clean(r.a, id));
    }

    // Invites

    /// No code when it was sent to them.
    pub const Invited = struct { person: store.Person, code: ?[]const u8 };
    pub const invite_time = 7 * 86_400;
    /// How long the address of an invite stays after it ran out.
    const keep_invites = 30 * 86_400;

    /// A code such as h7Qw-2mXv-9Rk4-tB81, without the letters and digits that are easy to mix up.
    pub fn newInvite(r: R) E![]const u8 {
        const letters = "23456789abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ";
        const out = try r.a.alloc(u8, 19);
        for (out, 0..) |*o, i| o.* = if (i % 5 == 4) '-' else letter: while (true) {
            var b: [1]u8 = undefined;
            r.io.randomSecure(&b) catch return r.internal("no secure random numbers", .{});
            // So that each one is as likely.
            if (b[0] < 256 / letters.len * letters.len) break :letter letters[b[0] % letters.len];
        };
        return out;
    }

    fn isOwner(a: boards.Actor) bool {
        return !a.automated() and eql(u8, a.person, a.owner);
    }

    fn onlyOwner(x: *const Access, r: R) E {
        return r.fail(403, "Only the owner of {s} can do that.", .{if (x.teams) "your team" else "this Boardie"});
    }

    /// Refuses whoever can't invite people at all.
    fn mayInvite(x: *const Access, t: *Tx) E!void {
        const everybody = if (x.door) |d| d.invites else false;
        if (t.actor.automated() or !(everybody or isOwner(t.actor))) return x.onlyOwner(t.r);
    }

    /// Refuses when somebody isn't the actor's to remove, or to make a new link for.
    fn mayManage(x: *const Access, t: *Tx, p: store.Person) E!void {
        if (!isOwner(t.actor) and !(p.by(t.actor.person) and p.invited())) return x.onlyOwner(t.r);
    }

    /// Refuses when the actor can't invite anybody else. Whoever was removed doesn't count.
    fn inviteLeft(x: *const Access, t: *Tx) E!void {
        const d = x.door orelse return;
        var n: usize = 0;
        for (try store.people(t.c, t.r, t.actor.owner)) |p| n += @intFromBool(p.by(t.actor.person));
        try d.left(d.of, t.r, n);
    }

    /// Adds somebody who can come in with a link, once, for a week. Boards can be shared with them
    /// before that.
    pub fn invite(t: *Tx, x: *Access, name: []const u8, email: []const u8) E!Invited {
        const r = t.r;
        try x.mayInvite(t);
        const to = try x.inviteAddress(r, email);
        if (x.door != null) try store.lockTeam(t.c, r, t.actor.owner);
        const owner = t.actor.owner;
        const code = try newInvite(r);
        const p: store.Person = .{ .ref = try cleanFace(t, owner, .{ .name = name }, try r.newId()), .owner = owner, .invite_until = .{ .us = r.now().us + invite_time * 1_000_000 }, .invite_email = to, .invited_by = t.actor.person, .created_at = r.now() };
        // They may have left while this waited.
        if (try store.findPerson(t.c, r, t.actor.person) == null) return r.fail(401, "Sign in first.", .{});
        try x.inviteLeft(t);
        if (x.door) |d| try d.take(t);
        try store.insertPerson(t.c, r, p, &hash(code));
        try tellOf(t, "person.added", p.ref);
        return .{ .person = p, .code = code };
    }

    /// The ID of the owner of the team that somebody is on. It is for whoever runs the server, because it finds
    /// people in every team.
    pub fn teamOf(x: *Access, r: R, email: []const u8) E!m.Id {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        const p = try store.personByEmail(c, r, rules.trim(email)) orelse return r.fail(404, "Nobody here has the email address {s}.", .{email});
        return p.owner;
    }

    /// Keeps a team out until it is resumed. Its people can sign in, and see only that it is paused, and its
    /// agents and scripts are refused. Nothing is deleted. Pausing it again replaces the message.
    pub fn pauseTeam(x: *Access, r: R, owner: m.Id, message: []const u8) E!void {
        if (!x.teams) return r.fail(422, "Only a team can be paused, and this Boardie is for one team. BOARDIE_TEAMS=true is for several.", .{});
        const clean = rules.trim(message);
        if (rules.nth(clean, 500) != null) return r.fail(422, "The message can’t be longer than 500 characters.", .{});
        if (!rules.savable(clean)) return r.fail(422, not_savable, .{});
        return x.b.write(r, putPause, .{ owner, store.Pause{ .message = if (clean.len > 0) clean else null, .at = r.now() } });
    }

    fn putPause(t: *Tx, owner: m.Id, p: store.Pause) E!void {
        try store.pauseTeam(t.c, t.r, owner, p);
        t.recheck = true;
    }

    /// Does nothing when the team isn't paused.
    pub fn resumeTeam(x: *Access, r: R, owner: m.Id) E!void {
        return x.b.write(r, endPause, .{owner});
    }

    fn endPause(t: *Tx, owner: m.Id) E!void {
        try store.resumeTeam(t.c, t.r, owner);
    }

    /// Why a team can't use its boards now, or null. Without several teams, this asks nobody.
    pub fn paused(x: *Access, r: R, owner: m.Id) E!?store.Pause {
        if (!x.teams) return null;
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return store.teamPause(c, r, owner);
    }

    /// Makes a new team, whose owner can come in with the link, once, for a week. It is for whoever runs an
    /// install with several teams.
    pub fn addTeam(x: *Access, r: R, name: []const u8) E!Invited {
        if (!x.teams) return r.fail(422, "This Boardie is for one team. BOARDIE_TEAMS=true is for several.", .{});
        return x.b.write(r, beginTeam, .{ x, name });
    }

    fn beginTeam(t: *Tx, x: *Access, name: []const u8) E!Invited {
        const r = t.r;
        const code, const id = .{ try newInvite(r), try r.newId() };
        const p: store.Person = .{ .ref = try cleanFace(t, id, .{ .name = name }, id), .owner = id, .invite_until = .{ .us = r.now().us + invite_time * 1_000_000 }, .created_at = r.now() };
        if (x.door) |d| try d.take(t);
        try store.insertPerson(t.c, r, p, &hash(code));
        return .{ .person = p, .code = code };
    }

    /// Whether somebody could sign in once, but only with an OpenID Connect provider that isn't set up any
    /// more. Nobody else can pick them.
    pub fn lockedOut(p: store.Person, issuer: []const u8) bool {
        return p.canSignIn() and p.password_hash.len == 0 and !std.mem.eql(u8, p.oidc_issuer, issuer);
    }

    /// Makes a new link for somebody who can't sign in: they haven't come in yet, or only on the local
    /// network, or are locked out. The one before stops working. Whoever invited them can do
    /// it until they come in, and the owner always.
    pub fn inviteAgain(t: *Tx, x: *Access, id: m.Id, email: []const u8) E!Invited {
        const r = t.r;
        const owner = t.actor.owner;
        try x.mayInvite(t);
        if (isOwner(t.actor)) try browsers.mustKnowOwner(t.c, r, owner);
        const to = try x.inviteAddress(r, email);
        if (x.door != null) try store.lockTeam(t.c, r, owner);
        var p = try store.personOf(t.c, r, owner, try rules.clean(r.a, id));
        try x.mayManage(t, p);
        if (p.owns() or (p.canSignIn() and !lockedOut(p, x.issuer))) return r.fail(409, "{s} can already sign in.", .{p.ref.name});
        if (!p.canSignIn() and (p.invite_until == null or p.invite_until.?.us < r.now().us)) if (x.door) |d| try d.take(t);
        const code = try newInvite(r);
        p.invite_until = .{ .us = r.now().us + invite_time * 1_000_000 };
        p.invite_email = to;
        try store.setInvite(t.c, r, p.ref.id, &hash(code), p.invite_until, to);
        return .{ .person = p, .code = code };
    }

    /// The address to send an invite to, or nothing without one.
    fn inviteAddress(x: *const Access, r: R, email: []const u8) E![]const u8 {
        if (email.len == 0) return "";
        if (x.mailer == null) return r.fail(422, "This install can’t send email. Make a link, and send it yourself.", .{});
        return cleanEmail(r, email);
    }

    /// Emails an invite that has an address. Whoever invites then never sees the link, so opening it shows that
    /// the address is theirs, and it needs no code. See ADR-025. When it can't be sent, they do get the link,
    /// and the address has to be confirmed after all.
    pub fn deliver(x: *Access, r: R, a: boards.Actor, i: Invited) E!Invited {
        const p, const code = .{ i.person, i.code.? };
        if (p.invite_email.len == 0) return i;
        const mailer = x.mailer.?;
        const by, const taken = found: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :found .{ try store.thePerson(c, r, a.person), x.teams and try store.personByEmail(c, r, p.invite_email) != null };
        };
        // Anybody can call themselves anything, so strangers are told their confirmed address instead.
        const who = if (!x.teams) by.ref.name else if (by.email.len > 0) by.email else "Somebody";
        const at = try r.print("{s}/join/{s}", .{ mailer.home, code });
        x.send(r, p.owner, p.invite_email, .{
            .subject = "You’re invited to Boardie",
            .text = try r.print("{s} wants to share boards with you on Boardie, a small and fast kanban board.", .{who}),
            .button = "See the invitation",
            .link = at,
            // Only they are told that the address is used. Whoever invites them isn't.
            .note = if (taken)
                "You already sign in to Boardie with this address, and an address can be in one team only. To join this team too, use a different address there. The link works once, for 7 days."
            else
                "The link works once, for 7 days. If you don’t know who this is, you can ignore this email.",
            .other = if (x.teams) "I don’t want to join" else "",
            .other_link = try r.print("{s}?no", .{at}),
        }) catch {
            try x.b.write(r, notSent, .{ p.ref.id, @as([]const u8, &hash(code)) });
            var known = i;
            known.person.invite_email = "";
            return known;
        };
        return .{ .person = p, .code = null };
    }

    fn notSent(t: *Tx, id: m.Id, hashed: []const u8) E!void {
        try store.forgetInviteEmail(t.c, t.r, id, hashed);
    }

    /// For counting emails: most mail servers deliver noor+boards@ to noor@, so any number of addresses can be
    /// one person.
    pub fn mailbox(r: R, email: []const u8) E![]const u8 {
        const at = std.mem.findScalarLast(u8, email, '@') orelse email.len;
        const plus = std.mem.findScalar(u8, email[0..at], '+') orelse at;
        // Only A to Z have capitals here: others can make a different address the same.
        return std.ascii.allocLowerString(r.a, try std.mem.concat(r.a, u8, &.{ email[0..plus], email[at..] }));
    }

    /// Sends an email that a team asked for, unless that was too many.
    fn send(x: *Access, r: R, team: m.Id, email: []const u8, e: mail.Email) E!void {
        const gpa = x.b.db.gpa;
        const key = try r.print("{s} {s}", .{ team, try mailbox(r, email) });
        if (try x.mails.count(gpa, r, key, 1) > 5) return r.fail(429, "Too many emails were sent to this address. Try again tomorrow.", .{});
        if (try x.mails.count(gpa, r, team, 1) > 50) return r.fail(429, "Your team asked for too many emails. Try again tomorrow.", .{});
        x.mailer.?.send(gpa, r.io, email, e, 20) catch |why| {
            _ = try x.mails.count(gpa, r, key, -1);
            _ = try x.mails.count(gpa, r, team, -1);
            std.log.err("sending an email failed: {t}", .{why});
            return r.fail(424, not_sent, .{});
        };
    }

    pub const not_sent = "The email couldn’t be sent. Check the address, or try again later.";

    /// Whether somebody can only have the link from an email to this address.
    fn proven(p: store.Person, email: []const u8) bool {
        return p.invite_email.len > 0 and std.ascii.eqlIgnoreCase(p.invite_email, email);
    }

    /// For whoever has the link of an invite, and doesn't want it. Nothing of it stays.
    pub fn decline(t: *Tx, x: *Access, code: []const u8) E!void {
        const c, const r = .{ t.c, t.r };
        var p = try invited(c, r, x.issuer, code);
        if (x.door != null) {
            try store.lockTeam(c, r, p.owner);
            p = try invited(c, r, x.issuer, code);
        }
        if (!p.invited()) return r.fail(409, "You already use this Boardie. Its owner can remove you.", .{});
        // Whoever has the link isn't signed in.
        t.actor = .of(p);
        if (!p.owns()) return leave(t, p);
        try store.deleteInvited(c, r, p.ref.id);
        try tellGone(t, p);
    }

    /// Every way that somebody goes, also when only their invite does. The caller checks that it is allowed, and
    /// has locked the team.
    fn leave(t: *Tx, p: store.Person) E!void {
        try t.leaveAll(p.ref);
        try store.removePerson(t.c, t.r, p.ref.id, t.r.now());
        try tellGone(t, p);
    }

    pub fn tellGone(t: *Tx, p: store.Person) E!void {
        var w = t.begin("person.removed");
        try w.gone("person", p.ref.id);
        try w.save();
        t.recheck = true;
    }

    /// Whether somebody signs in with this address, on any team.
    pub fn uses(c: *store.Connection, r: R, email: []const u8) E!bool {
        return try store.personByEmail(c, r, email) != null;
    }

    /// Forgets the addresses of invites that ran out a while ago, and teams that nobody came to.
    pub fn tidy(t: *Tx) E!void {
        try store.forgetInvites(t.c, t.r, .{ .us = t.r.now().us - keep_invites * 1_000_000 });
    }

    // The terms

    /// Saves that somebody agreed. version is what they saw, which has to be the one of now.
    fn agree(x: *const Access, t: *Tx, person_id: m.Id, given: []const u8) E!void {
        const now = x.terms orelse return;
        if (given.len == 0) return t.r.fail(422, "Agree to the terms of use to go on.", .{});
        if (!eql(u8, given, now.version)) return t.r.fail(422, "The terms of use have changed. Reload this page to see the new ones.", .{});
        try store.acceptTerms(t.c, t.r, person_id, .{ .version = now.version, .at = t.r.now() });
    }

    /// For the actor, when the terms changed after they came in.
    pub fn acceptTerms(t: *Tx, x: *Access, given: []const u8) E!void {
        try x.agree(t, (try myself(t)).ref.id, given);
    }

    /// Whether somebody hasn't agreed to the terms of now yet.
    pub fn mustAgree(x: *Access, r: R, id: m.Id) E!bool {
        const now = x.terms orelse return false;
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return !try store.hasAccepted(c, r, id, now.version);
    }

    fn invited(c: *store.Connection, r: R, issuer: []const u8, code: []const u8) E!store.Person {
        const p = try store.personByInvite(c, r, &hash(code));
        if (p == null or p.?.invite_until.?.us < r.now().us or (p.?.canSignIn() and !lockedOut(p.?, issuer))) return r.fail(404, "This link has expired or was already used. Ask for a new one.", .{});
        return p.?;
    }

    /// Who a link is for, and who sent it.
    pub fn whoseInvite(x: *Access, r: R, code: []const u8) E![2]store.Person {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        const p = try invited(c, r, x.issuer, code);
        if (try store.findPerson(c, r, p.owner)) |owner| return .{ p, owner };
        // The owner deleted their account, and the team went on.
        return .{ p, try store.thePerson(c, r, p.invited_by orelse p.owner) };
    }

    /// How somebody who was invited will sign in: an email and password, or the sign-in they just used.
    pub const Joining = struct { name: []const u8 = "", color: ?PersonColor = null, email: []const u8 = "", password_hash: []const u8 = "", issuer: []const u8 = "", subject: []const u8 = "", terms: []const u8 = "", proof: ?Proof = null };

    /// Whether somebody has to choose a password to come in with their invite. Not from where people pick
    /// who they are. Whoever was here before only gets a link to be able to sign in, so they always do.
    pub fn needsPassword(p: store.Person, trusted: bool) bool {
        return !trusted or !p.invited();
    }

    // With several teams, an email address counts only once whoever adds it has typed the code that was sent
    // there, or opened the link above it. Otherwise anybody could take the address of somebody else, who then
    // couldn't use it any more. See ADR-022.

    /// What somebody gave to confirm an address, and whether they still have to.
    const Proof = struct { x: *Access, code: []const u8, missing: *bool };

    /// A code works at least this long, in seconds, and at most twice as long.
    const code_time = 30 * 60;

    /// Ends the transaction unless the address needs no code, or this is the right one.
    fn confirm(proof: Proof, t: *Tx, p: store.Person, email: []const u8) E!void {
        const x, const r = .{ proof.x, t.r };
        if (!x.teams) return;
        var given: std.ArrayList(u8) = .empty;
        var parts = std.mem.tokenizeAny(u8, proof.code, " \t\r\n");
        while (parts.next()) |part| try given.appendSlice(r.a, part);
        if (given.items.len == 0) {
            proof.missing.* = true;
            return r.fail(422, "The address isn’t confirmed yet.", .{});
        }
        const key = try r.print("{s} {s}", .{ p.owner, email });
        if (try x.wrong_codes.count(x.b.db.gpa, r, key, 1) > 10) return r.fail(429, "Too many wrong codes for this address. Try again tomorrow.", .{});
        for (0..2) |ago| {
            const right = try x.codeFor(r, p, email, @intCast(ago));
            if (given.items.len == right.len and std.crypto.timing_safe.eql([6]u8, given.items[0..6].*, right)) {
                _ = try x.wrong_codes.count(x.b.db.gpa, r, key, -1);
                return;
            }
        }
        // Forbidden, so that the web app can tell it from a problem with the rest.
        return r.fail(403, "That code isn’t right, or it is too old. Check the last email, or send it again.", .{});
    }

    /// Made from who it is for and the time, so there is nothing to keep, and every server on the same database
    /// knows it. ago is how many times code_time has passed since it was new.
    fn codeFor(x: *const Access, r: R, p: store.Person, email: []const u8, ago: i64) E![6]u8 {
        // Only A to Z have capitals here: others can make a different address the same.
        const about = try r.print("{s}\n{s}\n{d}", .{ p.ref.id, try std.ascii.allocLowerString(r.a, email), @divFloor(Io.Clock.real.now(r.io).toSeconds(), code_time) - ago });
        var made: [Hmac.mac_length]u8 = undefined;
        Hmac.create(&made, about, &x.codes);
        var out: [6]u8 = undefined;
        _ = std.mem.print(&out, "{d:0>6}", .{std.mem.readInt(u64, made[0..8], .big) % 1_000_000}) catch unreachable;
        return out;
    }

    /// Sends a code to an address, also when somebody already has it: only the email there says that. at is
    /// where the link in the email leads.
    fn sendCode(x: *Access, r: R, p: store.Person, email: []const u8, at: []const u8) E!void {
        const mailer = x.mailer orelse return r.fail(422, "This install can’t send email, which is needed to add an address.", .{});
        const code = try x.codeFor(r, p, email, 0);
        const taken = taken: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :taken try uses(c, r, email);
        };
        // Nothing that somebody typed is in here, or anybody could write to others through this.
        try x.send(r, p.owner, email, if (taken) .{
            .subject = "You already use this address",
            .text = "Somebody asked to add this email address, but you already sign in with it.",
            .button = "Sign in",
            .link = try r.print("{s}/sign-in", .{mailer.home}),
            .note = "An address can be in one team only. To join another one, use a different address. If this wasn’t you, you can ignore this email.",
        } else .{
            .subject = "Confirm your email address",
            .text = "Somebody, probably you, wants to sign in to Boardie with this address.",
            .button = "Confirm my address",
            // Opening it saves nothing by itself, see ADR-022. What is after the # stays in the browser.
            .link = try r.print("{s}{s}#code={s}&email={s}", .{ mailer.home, at, code, try oidc.escaped(r, email) }),
            .code = &code,
            .note = "Both work for 30 minutes. Don’t give them to anybody. If you didn’t ask for this, you can ignore this email.",
        });
    }

    /// Lets somebody in with an invite, which then stops working. Nobody, when the address has to be confirmed
    /// first: then a code was sent there.
    pub fn joinWithPassword(x: *Access, r: R, code: []const u8, how: Joining, password: []const u8, email_code: []const u8, trusted: bool) E!?store.Person {
        // First, because a wrong link is no reason to spend time on the password.
        const p = (try x.whoseInvite(r, code))[0];
        var j = how;
        if (how.email.len > 0 or password.len > 0 or needsPassword(p, trusted)) {
            j.email = try cleanEmail(r, how.email);
            j.password_hash = try x.hashPassword(r, password);
        }
        var missing = false;
        j.proof = .{ .x = x, .code = email_code, .missing = &missing };
        return x.b.write(r, join, .{ x, x.issuer, code, j }) catch |e| {
            if (!missing) return e;
            try x.sendCode(r, p, j.email, try r.print("/join/{s}", .{code}));
            return null;
        };
    }

    pub fn join(t: *Tx, x: *Access, issuer: []const u8, code: []const u8, j: Joining) E!store.Person {
        var p = try invited(t.c, t.r, issuer, code);
        if (x.door != null) {
            // Another server may have let them in while this one waited. The team comes first, as in Go, so
            // that two servers never wait for each other.
            try store.lockTeam(t.c, t.r, p.owner);
            p = try invited(t.c, t.r, issuer, code);
        }
        t.actor = .of(p);
        const a = try open(t);
        p.ref = try cleanFace(t, p.owner, .{ .name = if (j.name.len > 0) j.name else p.ref.name, .color = j.color orelse std.meta.stringToEnum(PersonColor, p.ref.color) }, p.ref.id);
        try x.agree(t, p.ref.id, j.terms);
        if (j.email.len > 0 and !proven(p, j.email)) try confirm(j.proof.?, t, p, j.email);
        p.named = true;
        p.email = j.email;
        p.password_hash = j.password_hash;
        p.oidc_issuer = j.issuer;
        p.oidc_subject = j.subject;
        try store.setInvite(t.c, t.r, p.ref.id, null, null, "");
        if (x.door) |d| if (j.email.len > 0) try d.came(t, j.email);
        // Elsewhere it may be somebody who only picked this name.
        try store.endSessions(t.c, t.r, p.ref.id);
        t.actor = .of(p);
        try tellOf(t, "person.changed", p.ref);
        return save(t, a, p);
    }

    /// Ends somebody's access at once, and that of their agents. What they wrote stays, and the boards
    /// that only they managed go to the owner. Whoever invited them can take that back until they come in.
    pub fn remove(t: *Tx, x: *Access, id: m.Id) E!void {
        try x.mayInvite(t);
        if (x.door != null) try store.lockTeam(t.c, t.r, t.actor.owner);
        const p = try store.personOf(t.c, t.r, t.actor.owner, try rules.clean(t.r.a, id));
        try x.mayManage(t, p);
        if (p.owns()) return t.r.fail(409, "This {s} is yours, so you can’t be removed.", .{if (x.teams) "team" else "Boardie"});
        try leave(t, p);
    }

    // Leaving

    /// What stays of a name when a person wants it gone.
    const somebody = "Someone who left";

    /// What deleting an account does.
    pub const Leaving = struct {
        fates: []const boards.Fate,
        /// Those the person invited who haven't come in yet. Their links stop working.
        invited: []const store.Person,
        /// Nobody else came in, so the whole team goes with them.
        team: bool,
    };

    /// What deleteMe would do for the actor.
    pub fn leaving(x: *Access, r: R, a: boards.Actor) E!Leaving {
        if (a.automated()) return r.fail(403, "Only a person can do this.", .{});
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return x.wouldLeave(c, r, a);
    }

    fn wouldLeave(x: *const Access, c: *store.Connection, r: R, a: boards.Actor) E!Leaving {
        if (eql(u8, a.person, a.owner) and !x.teams) return r.fail(409, "This Boardie is yours, and can’t go on without you. To delete everything, remove it from your server.", .{});
        const all = try store.people(c, r, a.owner);
        const team = x.teams and for (all) |p| {
            if (!eql(u8, p.ref.id, a.person) and !p.invited()) break false;
        } else true;
        var invited_too: std.ArrayList(store.Person) = .empty;
        for (all) |p| if (p.invited() and (team or p.by(a.person))) try invited_too.append(r.a, p);
        return .{ .fates = try boards.allFates(c, r, a.person), .invited = invited_too.items, .team = team };
    }

    /// Deletes the account of the actor, who enters their password again when they have one. What they wrote on
    /// the boards of others stays there. With forget, their name doesn't. admins has who becomes the admin of a
    /// board, where they don't want it to be the first one who can. When nobody else on their team ever came in,
    /// the team goes with everything it has. Then the caller deletes its files.
    pub fn deleteMe(x: *Access, r: R, a: boards.Actor, password: []const u8, forget: bool, admins: *const std.json.ObjectMap) E!bool {
        if (a.automated()) return r.fail(403, "Only a person can do this.", .{});
        const was = try x.person(r, a.person);
        if (was.password_hash.len > 0 and !try x.checkPassword(r, password, was.password_hash)) return r.fail(422, "The password isn’t right.", .{});
        return x.b.change(r, a, "", depart, .{ x, was.password_hash, forget, admins });
    }

    fn depart(t: *Tx, x: *Access, checked: []const u8, forget: bool, admins: *const std.json.ObjectMap) E!bool {
        const c, const r, const a = .{ t.c, t.r, t.actor };
        try store.lockTeam(c, r, a.owner);
        const p = try stillHere(t);
        if (!eql(u8, p.password_hash, checked)) return r.fail(401, "Sign in first.", .{});
        try browsers.mustKnow(c, r, p);
        const v = try x.wouldLeave(c, r, a);
        if (v.team) {
            try dropTeam(t, x, a.owner);
            return true;
        }
        for (v.invited) |i| try leave(t, i);
        if (forget) t.actor.name, t.actor.person_name, t.actor.picture = .{ somebody, somebody, null };
        try t.depart(admins);
        try store.removePerson(c, r, p.ref.id, r.now());
        if (forget) {
            const now = t.actor;
            t.actor = a;
            try t.rename(somebody);
            t.actor = now;
            try store.renameRemoved(c, r, p.ref.id, somebody);
        }
        try tellGone(t, p);
        return false;
    }

    /// The ID of a team, which is that of its owner, from that or from the email address of anybody on it, and
    /// its people. The owner can have left. It is for whoever runs the server.
    pub fn whoIsOn(x: *Access, r: R, which: []const u8) E!struct { m.Id, []const store.Person } {
        if (!x.teams) return r.fail(422, "This Boardie is for one team. BOARDIE_TEAMS=true is for several.", .{});
        const id = try rules.parseId(r.a, which) orelse try x.teamOf(r, which);
        const all = try x.people(r, id);
        if (all.len == 0) return r.fail(404, "There is no team with this ID.", .{});
        return .{ id, all };
    }

    /// Deletes a team with its people and boards, at once. Then the caller deletes its files. It also works when
    /// its owner never came in.
    pub fn deleteTeam(x: *Access, r: R, owner: m.Id) E!void {
        return x.b.write(r, endTeam, .{ x, owner });
    }

    fn endTeam(t: *Tx, x: *Access, owner: m.Id) E!void {
        try store.lockTeam(t.c, t.r, owner);
        try dropTeam(t, x, owner);
    }

    fn dropTeam(t: *Tx, x: *Access, owner: m.Id) E!void {
        try store.deleteTeam(t.c, t.r, owner);
        if (x.door) |d| try d.team_left(t);
        t.recheck = true;
    }

    // Signing in

    /// Gives the actor an email and password.
    /// The owner can change how people sign in with it: it is both or neither.
    /// Nobody, when the address has to be confirmed first.
    pub fn addPassword(x: *Access, r: R, a: boards.Actor, email: []const u8, email_code: []const u8, password: []const u8, sign_in: SignInPatch) E!?store.Person {
        if (x.teams and (sign_in.localSignIn != null or sign_in.hiddenIsLocal != null)) return r.fail(403, everybody_signs_in, .{});
        const clean = try cleanEmail(r, email);
        var missing = false;
        const proof: Proof = .{ .x = x, .code = email_code, .missing = &missing };
        return x.b.change(r, a, "", putPassword, .{ clean, try x.hashPassword(r, password), sign_in, proof }) catch |e| {
            if (!missing) return e;
            try x.sendCode(r, try x.person(r, a.person), clean, "/settings");
            return null;
        };
    }

    fn putPassword(t: *Tx, email: []const u8, hashed: []const u8, sign_in: SignInPatch, proof: Proof) E!store.Person {
        const a = try open(t);
        var p = try myself(t);
        if (p.password_hash.len > 0) return t.r.fail(409, "There is already an email and password. Sign in with them.", .{});
        try browsers.mustKnow(t.c, t.r, p);
        try confirm(proof, t, p, email);
        p.email = email;
        p.password_hash = hashed;
        if (proof.x.door) |d| try d.came(t, email);
        try store.deleteResetLinks(t.c, t.r, p.ref.id);
        // Elsewhere it may be somebody who only picked this name.
        try store.endSessions(t.c, t.r, p.ref.id);
        const saved = try save(t, a, p);
        if (sign_in.localSignIn == null and sign_in.hiddenIsLocal == null) return saved;
        if (!saved.owns()) return t.r.fail(403, "Only the owner of this Boardie can do that.", .{});
        try setSignIn(t, sign_in);
        return saved;
    }

    /// The person that the email and password are from.
    pub fn signIn(x: *Access, r: R, email: []const u8, password: []const u8) E!store.Person {
        const p = found: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :found try store.personByEmail(c, r, rules.trim(email));
        };
        // A browser where this person signed in before can always try, so that nobody can lock them out. The
        // answer is the same for an address that nobody has.
        if (r.familiar.len == 0 or p == null or !eql(u8, r.familiar, p.?.ref.id)) {
            if (try x.wrong.count(x.b.db.gpa, r, email, 0) >= most_wrong) return r.fail(429, "Too many wrong passwords for this address. Try again in an hour, choose a new password, or use a browser where you signed in before.", .{});
        }
        // Takes as long for nobody, so that it doesn't show whether somebody is known.
        const known = p != null and p.?.password_hash.len > 0;
        const right = try x.checkPassword(r, password, if (known) p.?.password_hash else try x.nobodysHash(r));
        if (!known or !right) {
            _ = try x.wrong.count(x.b.db.gpa, r, email, 1);
            return r.fail(401, "That email and password don’t match.", .{});
        }
        return p.?;
    }

    fn nobodysHash(x: *Access, r: R) E![]const u8 {
        x.making.lockUncancelable(r.io);
        defer x.making.unlock(r.io);
        if (x.nobodys == null) x.nobodys = try x.b.db.gpa.dupe(u8, try x.hashPassword(r, try secretText(r)));
        return x.nobodys.?;
    }

    /// Also signs out every browser of that person, and pauses some of their agents and scripts with it,
    /// or changes nothing at all.
    pub fn changePassword(x: *Access, r: R, a: boards.Actor, current: []const u8, next: []const u8, pause_these: []const m.Id) E!store.Person {
        const p = try x.person(r, a.person);
        if (p.password_hash.len == 0) return r.fail(422, "There is no password yet.", .{});
        if (!try x.checkPassword(r, current, p.password_hash)) return r.fail(422, wrong_password, .{});
        return x.b.change(r, a, "", putChanged, .{ p.password_hash, try x.hashPassword(r, next), pause_these });
    }

    const wrong_password = "The current password isn’t right.";

    fn putChanged(t: *Tx, checked: []const u8, hashed: []const u8, these: []const m.Id) E!store.Person {
        const a = try open(t);
        var p = try myself(t);
        // It may have been reset since, by somebody who no longer trusts whoever has the old one.
        if (!eql(u8, p.password_hash, checked)) return t.r.fail(422, wrong_password, .{});
        const all = try store.agents(t.c, t.r, p.ref.id);
        const picked = try t.r.a.alloc(m.Agent, these.len);
        for (these, picked) |id, *g| g.* = all[try find(t.r, all, id)];
        try pause(t, picked);
        p.password_hash = hashed;
        return endAll(t, a, p);
    }

    fn endAll(t: *Tx, a: store.Account, p: store.Person) E!store.Person {
        try store.deleteResetLinks(t.c, t.r, p.ref.id);
        try store.endSessions(t.c, t.r, p.ref.id);
        return save(t, a, p);
    }

    /// A link that sets a new password for somebody, for an hour. Others that were made before keep
    /// working, until one of them is used.
    pub fn resetLink(x: *Access, r: R, url: []const u8, p: store.Person) E![]const u8 {
        const token = try secretText(r);
        try x.b.write(r, keepLink, .{ p.ref.id, @as([]const u8, &hash(token)) });
        // After the #, so it stays out of server and proxy logs. Without an email, the page asks for one.
        return r.print("{s}/reset{s}#{s}", .{ url, if (p.email.len == 0) "?new" else "", token });
    }

    /// Whoever has an email address, or the owner when none is given.
    pub fn whose(x: *Access, r: R, email: []const u8) E!store.Person {
        if (x.teams and email.len == 0) return r.fail(422, "Give an email address: each team has its own owner.", .{});
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        if (email.len > 0) return try store.personByEmail(c, r, rules.trim(email)) orelse r.fail(404, "Nobody here has that email address.", .{});
        const a = try store.account(c, r) orelse return r.fail(404, "That account doesn’t exist.", .{});
        return store.thePerson(c, r, a.owner);
    }

    fn keepLink(t: *Tx, of: m.Id, hashed: []const u8) E!void {
        const now = t.r.now();
        try store.addResetLink(t.c, t.r, of, hashed, .{ .us = now.us + reset_time * 1_000_000 }, now);
    }

    const used = "This link has expired or was already used. Ask for a new one.";

    /// Sets a new password with the secret from a reset link. Somebody without an email needs one too.
    pub fn reset(x: *Access, r: R, token: []const u8, email: []const u8, password: []const u8, pause_all: bool) E!void {
        {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            _ = try store.resetLink(c, r, &hash(token), r.now()) orelse return r.fail(422, used, .{});
        }
        const hashed = try x.hashPassword(r, password);
        // Those were for the old one.
        x.wrong.forget(r, try x.b.write(r, putReset, .{ token, email, hashed, pause_all }));
    }

    fn putReset(t: *Tx, token: []const u8, email: []const u8, hashed: []const u8, pause_all: bool) E![]const u8 {
        // Again, now that nobody else can use it.
        const id = try store.resetLink(t.c, t.r, &hash(token), t.r.now()) orelse return t.r.fail(422, used, .{});
        var p = try store.thePerson(t.c, t.r, id);
        t.actor = .of(p);
        const a = try open(t);
        if (p.email.len == 0) p.email = try cleanEmail(t.r, email);
        if (pause_all) try pause(t, try store.agents(t.c, t.r, id));
        p.password_hash = hashed;
        _ = try endAll(t, a, p);
        return p.email;
    }

    // Signing in with a provider

    /// Whether somebody can connect another way to sign in from this browser, so that they hear it
    /// before they go there.
    pub fn mayLink(x: *Access, r: R, id: m.Id) E!void {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        try browsers.mustKnow(c, r, try store.thePerson(c, r, id));
    }

    pub fn link(t: *Tx, issuer: []const u8, subject: []const u8) E!store.Person {
        const a = try open(t);
        var p = try myself(t);
        try browsers.mustKnow(t.c, t.r, p);
        if (!p.canSignIn()) try store.endSessions(t.c, t.r, p.ref.id);
        p.oidc_issuer = issuer;
        p.oidc_subject = subject;
        return save(t, a, p);
    }

    /// Also signs out every browser of that person.
    pub fn unlink(t: *Tx) E!store.Person {
        const a = try open(t);
        var p = try myself(t);
        // The browser is trusted afterwards, so it has to be before.
        try browsers.mustKnow(t.c, t.r, p);
        p.oidc_issuer = "";
        p.oidc_subject = "";
        try store.endSessions(t.c, t.r, p.ref.id);
        return save(t, a, p);
    }

    /// The person that this sign-in was linked to. A matching email address is never enough.
    pub fn linked(x: *Access, r: R, issuer: []const u8, subject: []const u8) E!store.Person {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return try store.personByOidc(c, r, issuer, subject) orelse r.fail(401, "That sign-in isn’t linked to anyone here.", .{});
    }

    /// Notes that a person is here now.
    pub fn here(x: *Access, r: R, p: store.Person) E!void {
        const now = r.now();
        if (p.last_active_at == null or now.us - p.last_active_at.?.us > 60_000_000) try x.b.write(r, touchPerson, .{ p.ref.id, now });
    }

    fn touchPerson(t: *Tx, id: m.Id, now: m.Time) E!void {
        try store.touchPerson(t.c, t.r, id, now);
    }

    // Browser sessions

    fn sessionKey(b: *[43]u8, token: []const u8) []const u8 {
        return base64.Encoder.encode(b, &hash(token));
    }

    pub fn session(x: *Access, r: R, token: []const u8) E!?Session {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return keptSession(c, r, token);
    }

    /// Who a session is from, unless their sessions were ended. The request gets what the browser goes by.
    pub fn whoseSession(x: *Access, r: R, token: []const u8) E!?store.Person {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        const s = try keptSession(c, r, token) orelse return null;
        r.browser.key = s.browser;
        if (s.person.len == 0) return null;
        const p = try store.findPerson(c, r, s.person) orelse return null;
        return if (p.round == s.round) p else null;
    }

    /// Who a browser belongs to when nobody is signed in there.
    pub fn remembered(x: *Access, r: R) E!?store.Person {
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return browsers.remembered(c, r);
    }

    fn keptSession(c: *store.Connection, r: R, token: []const u8) E!?Session {
        var b: [43]u8 = undefined;
        const data = try store.session(c, r, sessionKey(&b, token)) orelse return null;
        // One of the Go server has another form, which never starts like this.
        if (data.bytes.len > 0 and data.bytes[0] != '{') {
            const s = gob.session(data.bytes) catch return null;
            return .{ .person = s.person, .round = s.round, .browser = s.browser };
        }
        return std.json.parseFromSliceLeaky(Session, r.a, data.bytes, .{ .ignore_unknown_fields = true }) catch null;
    }

    /// Starts a session in place of an earlier one, and returns what the browser gets to keep.
    pub fn startSession(x: *Access, r: R, before: []const u8, s: Session) E![]const u8 {
        const token = try secretText(r);
        try x.b.write(r, replaceSession, .{ before, token, s });
        return token;
    }

    fn replaceSession(t: *Tx, before: []const u8, token: []const u8, new: Session) E!void {
        const r = t.r;
        var s = new;
        if (before.len > 0) {
            // Somebody may still come back from a provider.
            if (s.trip == null) if (try keptSession(t.c, r, before)) |was| {
                s.trip = was.trip;
            };
            try endSession(t, before);
        }
        var b: [43]u8 = undefined;
        const data = try rules.json(r.a, s);
        try store.saveSession(t.c, r, sessionKey(&b, token), data, .{ .us = r.now().us + @as(i64, s.lasts()) * 1_000_000 });
    }

    /// Keeps what a visit to a provider needs with a session, or removes it.
    pub fn keepTrip(t: *Tx, token: []const u8, trip: ?Session.Trip) E!void {
        var s = try keptSession(t.c, t.r, token) orelse return;
        s.trip = trip;
        try updateSession(t, token, s);
    }

    /// Gives the browser of a session something to go by, and returns what it has if it already does.
    pub fn nameBrowser(t: *Tx, token: []const u8, fresh: []const u8) E![]const u8 {
        var s = try keptSession(t.c, t.r, token) orelse return "";
        if (s.browser.len > 0) return s.browser;
        s.browser = fresh;
        try updateSession(t, token, s);
        return fresh;
    }

    fn updateSession(t: *Tx, token: []const u8, s: Session) E!void {
        var b: [43]u8 = undefined;
        try store.updateSession(t.c, t.r, sessionKey(&b, token), try rules.json(t.r.a, s));
    }

    pub fn endSession(t: *Tx, token: []const u8) E!void {
        var b: [43]u8 = undefined;
        if (try store.deleteSession(t.c, t.r, sessionKey(&b, token)) > 0) t.recheck = true;
    }

    // Browsers that signed in before keep a cookie that says so. It gives no access. Their requests
    // and attempts are counted on their own instead of by address.

    fn signed(x: *Access, id: []const u8) [43]u8 {
        var mac: [32]u8 = undefined;
        Hmac.create(&mac, id, &x.cookies);
        var b: [43]u8 = undefined;
        _ = base64.Encoder.encode(&b, &mac);
        return b;
    }

    pub fn knownBrowser(x: *Access, cookie: []const u8) ?[]const u8 {
        const dot = std.mem.findScalar(u8, cookie, '.') orelse return null;
        if (cookie.len - dot - 1 != 43) return null;
        return if (std.crypto.timing_safe.eql([43]u8, cookie[dot + 1 ..][0..43].*, x.signed(cookie[0..dot]))) cookie[0..dot] else null;
    }

    /// Whoever leaves out this cookie gets a new one, but stays the same person. So it ends with the person
    /// who signed in there, whose attempts are counted. It doesn't for those who only picked a name, because
    /// anyone can be many of them.
    pub fn newBrowser(x: *Access, r: R, p: store.Person) E![]const u8 {
        const fresh = try secretText(r);
        const id = if (p.canSignIn()) try r.print("{s}_{s}", .{ fresh, p.ref.id }) else fresh;
        return r.print("{s}.{s}", .{ id, &x.signed(id) });
    }

    /// The person who signed in there, from what the cookie says about the browser.
    pub fn signedInBefore(r: R, browser: []const u8) E!?[]const u8 {
        if (browser.len <= 37 or browser[browser.len - 37] != '_') return null;
        return rules.parseId(r.a, browser[browser.len - 36 ..]);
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
        try nameFits(r, out, 80);
        return out;
    }

    const not_savable = "This contains characters that can’t be saved.";

    fn nameFits(r: R, name: []const u8, max: usize) E!void {
        if (rules.nth(name, max) != null) return r.fail(422, "The name can’t be longer than {d} characters.", .{max});
        if (!rules.savable(name)) return r.fail(422, not_savable, .{});
    }

    fn free(r: R, all: []const m.Agent, name: []const u8, except: ?usize) E!void {
        const small = try rules.lower(r.a, name);
        for (all, 0..) |g, i| {
            if (i != except and eql(u8, try rules.lower(r.a, g.name), small)) return r.fail(409, "That name is taken. Choose another one.", .{});
        }
    }

    const colors = [_][]const u8{ "blue", "amber", "green", "rose", "violet", "teal", "orange", "lime" };

    /// The first of the colors that the fewest agents have.
    fn nextColor(r: R, all: []const m.Agent) E![]const u8 {
        const others = try r.a.alloc([]const u8, all.len);
        for (all, others) |g, *o| o.* = g.color;
        return rarest(&colors, others);
    }

    /// The first color that the fewest have.
    fn rarest(choice: []const []const u8, taken: []const []const u8) []const u8 {
        var best: usize = 0;
        var fewest: usize = std.math.maxInt(usize);
        for (choice, 0..) |color, i| {
            var n: usize = 0;
            for (taken) |x| n += @intFromBool(eql(u8, x, color));
            if (n < fewest) best, fewest = .{ i, n };
        }
        return choice[best];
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
        const p = try stillHere(t);
        const all = try store.agents(t.c, t.r, t.actor.person);
        try free(t.r, all, n.name, null);
        const g: m.Agent = .{ .id = try t.r.newId(), .name = n.name, .color = try nextColor(t.r, all), .icon = n.icon, .kind = n.kind, .keyEnding = n.keyEnding, .createdAt = t.r.now(), .readOnly = n.readOnly, .paused = false };
        const trusted = try browsers.trusts(t.c, t.r, p);
        try store.insertAgent(t.c, t.r, t.actor.person, g, key_hash, !trusted);
        var w = t.begin("agent.connected");
        w.to = &.{t.actor.person};
        try w.set("agent", g.id, g);
        try w.save();
        return g;
    }

    pub fn changeAgent(t: *Tx, id: []const u8, p: AgentPatch) E!m.Agent {
        const r = t.r;
        _ = try stillHere(t);
        const all = try store.agents(t.c, r, t.actor.person);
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
        w.always = true;
        w.to = &.{t.actor.person};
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
        _ = try stillHere(t);
        const clean = try rules.clean(t.r.a, id);
        try t.takeBack(clean);
        if (try store.deleteAgent(t.c, t.r, t.actor.person, clean) == 0) return t.r.fail(404, disconnected, .{});
        var w = t.begin("agent.disconnected");
        w.to = &.{t.actor.person};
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
        const all = try store.agents(t.c, t.r, t.actor.person);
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
        if (g.paused) return r.fail(403, "Your access is paused. Only {s} can resume it, in Settings, under “Agents and scripts”.", .{k.whose.ref.name});
        if (try x.paused(r, k.whose.owner) != null) return r.fail(403, "Your access is paused, because the whole team’s is. Its people see why when they open Boardie.", .{});
        const now = r.now();
        if (g.lastActiveAt == null or now.us - g.lastActiveAt.?.us > 60_000_000) try x.b.write(r, touch, .{ g.id, now });
        return .{ .owner = k.whose.owner, .person = k.whose.ref.id, .person_name = k.whose.ref.name, .agent = g.id, .name = g.name, .color = g.color, .icon = g.icon, .read_only = g.readOnly };
    }

    fn touch(t: *Tx, id: m.Id, now: m.Time) E!void {
        try store.touchAgent(t.c, t.r, id, now);
    }
};

// Email addresses

/// Without the spaces around it.
pub fn cleanEmail(r: R, given: []const u8) E![]const u8 {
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
    "letter", "claude", "codex",  "gemini",   "grok", "cursor", "opencode", "pi",  "copilot", "robot",    "terminal",
    "code",   "clock",  "server", "database", "home", "mail",   "wrench",   "bug", "rocket",  "sparkles",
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

// Stop just before committing each change. HTTP timing cannot reliably put a
// password change between authenticating a request and committing its writes.
test "TestAResetWinsOverAChangeUnderWay" {
    const t = std.testing;
    var dir = t.tmpDir(.{});
    defer dir.cleanup();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r: rules.Request = .{ .io = t.io, .a = a, .browser = .{ .key = "first" } };
    const path = try r.print("sqlite:.zig-cache/tmp/{s}/board.db", .{dir.sub_path});
    var b: boards.Boards = .{ .db = try @import("main.zig").App.openDatabase(&r, a, path), .hub = .{ .gpa = a, .bell = -1 } };
    defer b.db.close(r.io);
    b.signs = .{ .gpa = a, .hub = &b.hub };
    b.text = .init(a, 0, "full");
    b.events = .init(a, 0);
    var x = Access{ .b = &b, .teams = false, .issuer = "", .cookies = @splat(0) };
    const original = try x.skip(&r, false);
    const actor = boards.Actor.of(original);
    try b.change(&r, actor, "", browsers.trust, .{original});
    var late: rules.Request = .{ .io = t.io, .a = a, .browser = .{ .person = actor.person, .round = original.round } };
    const email = "sam@example.com";
    const before = (try x.addPassword(&r, actor, email, "", "the old password", .{})).?;

    // An already authenticated request must be rejected after the first password.
    try t.expectError(error.Known, b.change(&late, actor, "", Access.addAgent, .{NewAgent{ .name = "Late" }}));
    try t.expectEqual(401, late.status);
    try t.expectError(error.Known, b.change(&late, actor, "", Access.approveAgent, .{ "Later", "", false }));
    try t.expectEqual(401, late.status);
    try t.expectError(error.Known, b.change(&late, actor, "", Access.changeMe, .{Access.FacePatch{ .name = "Eve's" }}));
    try t.expectEqual(401, late.status);
    try t.expectError(error.Known, b.change(&late, actor, "", Access.unlink, .{}));
    try t.expectEqual(401, late.status);
    try t.expectError(error.Known, x.mayLink(&late, actor.person));
    try t.expectEqual(403, late.status);
    try t.expectEqual(0, (try store.agents(&b.db.writer, &r, actor.person)).len);
    try t.expectEqualStrings(original.ref.name, (try x.person(&r, actor.person)).ref.name);

    // A password change read the old hash. A reset wins before it writes.
    try t.expect(try x.checkPassword(&r, "the old password", before.password_hash));
    const link = try x.resetLink(&r, "", before);
    try x.reset(&r, link[std.mem.findScalar(u8, link, '#').? + 1 ..], "", "from the reset", false);
    try t.expectError(error.Known, b.change(&r, actor, "", Access.putChanged, .{ before.password_hash, try x.hashPassword(&r, "from the old one"), &.{} }));
    try t.expectEqual(422, r.status);
    try t.expectError(error.Known, x.signIn(&r, email, "from the old one"));
    try t.expectEqual(401, r.status);
    const after = try x.signIn(&r, email, "from the reset");
    try t.expect(before.round != after.round);
}
