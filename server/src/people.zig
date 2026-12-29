//! The calls for the people who use this Boardie: coming in, inviting, and how they look.
const std = @import("std");
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const access = @import("access.zig");
const signin = @import("signin.zig");
const browsers = @import("browsers.zig");
const gravatar = @import("gravatar.zig");
const Access = access.Access;
const Call = main.Call;
const Reply = main.Reply;
const E = rules.Request.Error;

/// A person as the others see them, with more for the owner.
const Somebody = struct {
    id: m.Id,
    name: []const u8,
    color: []const u8,
    picture: ?[]const u8,
    owner: bool,
    invited: ?bool,
    /// Only where everybody has a number of invites.
    invitedByYou: ?bool = null,
    inviteUntil: ?m.Time = null,
    email: ?[]const u8 = null,
    canSignIn: ?bool = null,
    /// They have no password, and signed in with an OpenID Connect provider that isn't set up any more.
    lockedOut: ?bool = null,
    /// They can't sign in yet, and one of their browsers may add an email and password.
    trusted: ?bool = null,
    lastActiveAt: ?m.Time = null,
    onlyAdminOf: ?usize = null,

    fn of(c: *Call, db: *store.Connection, p: store.Person) E!Somebody {
        var s: Somebody = .{ .id = p.ref.id, .name = p.ref.name, .color = p.ref.color, .picture = p.ref.picture, .owner = p.owns(), .invited = if (p.invited()) true else null };
        if (c.app.config.beta_invites_each > 0 and p.by(c.v.actor.?.person)) s.invitedByYou = true;
        if (c.v.person == null or !c.v.person.?.owns()) {
            if (s.invitedByYou != null) {
                s.inviteUntil = p.invite_until;
                s.email = some(p.invite_email);
            }
            return s;
        }
        s.inviteUntil = p.invite_until;
        s.email = some(if (p.invited()) p.invite_email else p.email);
        s.canSignIn = p.canSignIn();
        if (Access.lockedOut(p, c.app.access.issuer)) s.lockedOut = true;
        s.lastActiveAt = p.last_active_at;
        if (!s.owner) {
            var n: usize = 0;
            for (try store.boardsOf(db, c.r, p.ref.id)) |b| n += @intFromBool(b.alone);
            if (n > 0) s.onlyAdminOf = n;
        }
        return s;
    }
};

fn some(text: []const u8) ?[]const u8 {
    return if (text.len > 0) text else null;
}

pub fn all(c: *Call) E!Reply {
    const db = try c.app.boards.db.read(c.r);
    defer c.app.boards.db.done(c.r, db);
    const everyone = try store.people(db, c.r, c.v.actor.?.owner);
    const out = try c.r.a.alloc(Somebody, everyone.len);
    for (everyone, out) |p, *o| o.* = try .of(c, db, p);
    for (try browsers.trustedPeople(db, c.r)) |id| for (out) |*o| {
        if (o.canSignIn == false and std.mem.eql(u8, o.id, id)) o.trusted = true;
    };
    return main.json(c.r, out);
}

/// A browser that wants to add an email and password as the person it picked.
const Ask = struct { id: m.Id, person: m.PersonRef, browser: []const u8, at: m.Time };

pub fn asks(c: *Call) E!Reply {
    try signin.owner(c);
    const db = try c.app.boards.db.read(c.r);
    defer c.app.boards.db.done(c.r, db);
    const waiting = try browsers.asks(db, c.r, c.v.person.?.ref.id);
    const out = try c.r.a.alloc(Ask, waiting.len);
    for (waiting, out) |b, *o| o.* = .{ .id = b.id, .person = (try store.thePerson(db, c.r, b.person)).ref, .browser = b.name, .at = b.at };
    return main.json(c.r, out);
}

pub fn answer(c: *Call, id: []const u8) E!Reply {
    try signin.owner(c);
    return c.save(browsers.answer, .{ id, (try c.take(struct { allow: bool })).allow });
}

/// Trying names and codes is slowed down.
fn slow(c: *Call) E!void {
    try c.app.arrivals.check(c.r, try c.attempts(), "Too many attempts. Wait a minute and try again.");
}

/// Refuses visits from where people have to sign in.
fn mayPick(c: *Call) E!void {
    if (!try c.app.trusts(c.r, c.v)) return c.r.fail(401, "You have to sign in from here.", .{});
}

pub fn pick(c: *Call, id: []const u8) E!Reply {
    try slow(c);
    const Password = struct { password: []const u8 = "" };
    const in: Password = if (c.body.len > 0) try c.take(Password) else .{};
    try mayPick(c);
    return signin.enterPicked(c, try c.app.access.pick(c.r, id, in.password));
}

pub fn addMyself(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Access.Face);
    try mayPick(c);
    return signin.enter(c, try c.app.boards.write(c.r, Access.addMyself, .{in}));
}

pub fn picture(c: *Call, id: []const u8) E!Reply {
    const whose = if (c.v.actor) |a| a.owner else whose: {
        try mayPick(c);
        break :whose (try c.app.access.account(c.r)).?.owner;
    };
    const bytes = try c.app.access.picture(c.r, whose, id);
    try c.r.header("cache-control", "private, max-age=31536000, immutable");
    try c.r.header("cross-origin-resource-policy", "same-origin");
    return .{ .kind = "image/jpeg", .body = bytes };
}

/// Gets the picture that somebody keeps at Gravatar for their email address.
pub fn useGravatar(c: *Call) E!Reply {
    const r = c.r;
    const given = (try c.take(struct { email: []const u8 = "" })).email;
    if (given.len > 254) return r.unfit(422, "expected length <= 254");
    try signin.person(c);
    const email = try access.cleanEmail(r, if (given.len > 0) given else (try c.app.access.person(r, c.v.actor.?.person)).email);
    const small = try c.app.attachments.squareOf(r, c.v.actor.?, try gravatar.picture(&c.app.fetch, r, c.app.config.gravatar, email, c.app.config.teams));
    return c.save(Access.setPicture, .{@as(?[]const u8, small)});
}

pub fn remove(c: *Call, id: []const u8) E!Reply {
    try signin.person(c);
    return c.save(Access.remove, .{ &c.app.access, id });
}

/// An invite, with its link when it wasn't emailed. That is only shown once.
fn link(c: *Call, comptime f: anytype, args: anytype) E!Reply {
    const made = try c.app.access.deliver(c.r, c.v.actor.?, try c.app.boards.change(c.r, c.v.actor.?, "", f, args));
    const db = try c.app.boards.db.read(c.r);
    defer c.app.boards.db.done(c.r, db);
    return main.json(c.r, .{ .person = try Somebody.of(c, db, made.person), .url = if (made.code) |code| @as(?[]const u8, try c.r.print("{s}/join/{s}", .{ c.app.config.url, code })) else null });
}

pub fn invite(c: *Call) E!Reply {
    const in = try c.take(struct { name: []const u8, email: []const u8 = "" });
    try signin.short(c, in.email, 254);
    return link(c, Access.invite, .{ &c.app.access, in.name, in.email });
}

pub fn inviteAgain(c: *Call, id: []const u8) E!Reply {
    const To = struct { email: []const u8 = "" };
    const in: To = if (c.body.len > 0) try c.take(To) else .{};
    try signin.short(c, in.email, 254);
    return link(c, Access.inviteAgain, .{ &c.app.access, id, in.email });
}

pub fn whoseInvite(c: *Call, code: []const u8) E!Reply {
    try slow(c);
    const p, const by = try c.app.access.whoseInvite(c.r, code);
    // The first person of a team joins nobody.
    const whose: ?[]const u8 = if (p.owns()) null else by.ref.name;
    return main.json(c.r, .{ .name = p.ref.name, .color = p.ref.color, .email = some(p.invite_email), .by = whose, .needsPassword = Access.needsPassword(p, try c.app.trusts(c.r, c.v)) });
}

pub fn join(c: *Call, code: []const u8) E!Reply {
    try slow(c);
    const in = try c.take(struct { name: []const u8 = "", color: ?Access.PersonColor = null, email: []const u8 = "", password: []const u8 = "", emailCode: []const u8 = "", terms: []const u8 = "" });
    try signin.short(c, in.emailCode, 20);
    try signin.short(c, in.terms, 100);
    const trusted = try c.app.trusts(c.r, c.v);
    return signin.enterConfirmed(c, try c.app.access.joinWithPassword(c.r, code, .{ .name = in.name, .color = in.color, .email = in.email, .terms = in.terms }, in.password, in.emailCode, trusted));
}

/// Says no to an invite.
pub fn decline(c: *Call, code: []const u8) E!Reply {
    try slow(c);
    try c.app.boards.write(c.r, Access.decline, .{ &c.app.access, code });
    return .{ .status = 204 };
}

/// Agrees to terms that changed after somebody came in.
pub fn agree(c: *Call) E!Reply {
    const in = try c.take(struct { version: []const u8 });
    try signin.short(c, in.version, 100);
    try signin.person(c);
    return c.save(Access.acceptTerms, .{ &c.app.access, in.version });
}

// Leaving

const Passed = struct { id: m.Id, board: []const u8, to: []const struct { id: m.Id, name: []const u8 } };

/// What deleting an account does.
pub fn leaving(c: *Call) E!Reply {
    const r = c.r;
    const v = try c.app.access.leaving(r, c.v.actor.?);
    var deleted: std.ArrayList([]const u8) = .empty;
    var passed: std.ArrayList(Passed) = .empty;
    var stay: usize = 0;
    for (v.fates) |f| {
        if (f.deleted) {
            try deleted.append(r.a, f.board.name);
        } else if (f.next.len > 0) {
            const to = try r.a.alloc(@typeInfo(@FieldType(Passed, "to")).pointer.child, f.next.len);
            for (f.next, to) |p, *o| o.* = .{ .id = p.id, .name = p.name };
            try passed.append(r.a, .{ .id = f.board.id, .board = f.board.name, .to = to });
        } else stay += 1;
    }
    const invited = try r.a.alloc([]const u8, v.invited.len);
    for (v.invited, invited) |p, *o| o.* = p.ref.name;
    return main.json(r, .{ .deleted = deleted.items, .passed = passed.items, .stay = stay, .invited = invited });
}

pub fn deleteMe(c: *Call) E!Reply {
    const app, const r = .{ c.app, c.r };
    try app.leavers.check(r, try c.attempts(), "Too many attempts. Wait a minute and try again.");
    // An object, by the ID of the board.
    const in = try c.take(struct { password: []const u8 = "", forgetName: bool = false, admins: std.json.Value = .null });
    try signin.short(c, in.password, 1000);
    const admins: std.json.ObjectMap = switch (in.admins) {
        .object => |o| o,
        .null => .empty,
        else => return r.unfit(422, "expected object"),
    };
    for (admins.values()) |x| if (x != .string) return r.unfit(422, "expected string");
    const who = c.v.actor.?;
    if (try app.access.deleteMe(r, who, in.password, in.forgetName, &admins)) app.deleteFiles(who.owner);
    return signin.signOut(c);
}
