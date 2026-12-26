//! The calls for signing in, and for managing agents and scripts.
const std = @import("std");
const eql = std.mem.eql;
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const network = @import("network.zig");
const access = @import("access.zig");
const boards = @import("boards.zig");
const Access = access.Access;
const Call = main.Call;
const Reply = main.Reply;
const E = rules.Request.Error;

const Credentials = struct { email: []const u8, password: []const u8 };
const Forgot = struct { email: []const u8 };
const Reset = struct { token: []const u8, email: []const u8 = "", password: []const u8, pauseAgents: bool = false };
const Change = struct { current: []const u8, password: []const u8, pauseAgents: []const m.Id = &.{} };

const done: Reply = .{ .status = 204 };

/// Guessing passwords is slowed down.
pub fn slow(c: *Call) E!void {
    try c.app.guesses.check(c.r, try c.counted(), "Too many attempts. Wait a minute and try again.");
}

/// Refuses agents and scripts. What gives or takes away access needs it.
pub fn person(c: *Call) E!void {
    const a = c.v.actor orelse return c.r.fail(401, "Sign in first.", .{});
    if (a.automated()) return c.r.fail(403, "Only a person can do this.", .{});
}

/// Refuses everyone but the owner. What is about the whole install needs it.
pub fn owner(c: *Call) E!void {
    try person(c);
    if (!c.v.person.?.owns()) return c.r.fail(403, "Only the owner of this Boardie can do this.", .{});
}

/// Lets somebody in.
pub fn enter(c: *Call, p: store.Person) E!Reply {
    try begin(c, .{ .person = p.ref.id, .round = p.round });
    try c.app.access.here(c.r, p);
    return done;
}

/// Starts a session, and lets the browser keep it.
pub fn begin(c: *Call, s: access.Session) E!void {
    try c.r.header("cache-control", "no-cache=\"Set-Cookie\"");
    const token = try c.app.access.startSession(c.r, c.session(), s);
    try c.keep(c.app.cookie, token, if (s.person.len > 0) access.session_time else 3600);
}

pub fn setup(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Credentials);
    return enter(c, try c.app.access.create(c.r, in.email, in.password));
}

pub fn skip(c: *Call) E!Reply {
    const in: access.Skip = if (c.body.len > 0) try c.take(access.Skip) else .{};
    const local = c.v.not_local == null or (in.hiddenIsLocal and c.v.not_local == .hidden);
    if (!c.v.browser or !local) return c.r.fail(403, "This only works from the local network. Create an account instead.", .{});
    return enter(c, try c.app.access.skip(c.r, in.hiddenIsLocal));
}

pub fn signIn(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Credentials);
    return enter(c, try c.app.access.signIn(c.r, in.email, in.password));
}

pub fn signOut(c: *Call) E!Reply {
    if (c.session().len > 0) {
        try c.app.boards.write(c.r, Access.endSession, .{c.session()});
        try c.r.header("cache-control", "no-cache=\"Set-Cookie\"");
        try c.keep(c.app.cookie, "", 0);
    }
    return done;
}

pub fn addPassword(c: *Call) E!Reply {
    try slow(c);
    try person(c);
    const in = try c.take(Credentials);
    return enter(c, try c.app.access.addPassword(c.r, c.v.actor.?, in.email, in.password));
}

pub fn changePassword(c: *Call) E!Reply {
    try slow(c);
    try person(c);
    const in = try c.take(Change);
    return enter(c, try c.app.access.changePassword(c.r, c.v.actor.?, in.current, in.password, in.pauseAgents));
}

pub fn forgot(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Forgot);
    try c.app.sendReset(c.r, in.email);
    return done;
}

pub fn reset(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Reset);
    try c.app.access.reset(c.r, in.token, in.email, in.password, in.pauseAgents);
    return done;
}

pub fn settings(c: *Call) E!Reply {
    try person(c);
    const Settings = struct { email: []const u8, localSignIn: []const u8, local: bool, notLocal: ?network.Reason, hiddenIsLocal: bool, oidcLinked: bool };
    const a = try c.app.access.account(c.r) orelse return c.r.fail(404, "That account doesn’t exist.", .{});
    const me = c.v.person.?;
    var why = c.app.network.notLocal(c.visit);
    if (why == .hidden and a.hidden_is_local) why = null;
    return main.json(c.r, Settings{ .email = me.email, .localSignIn = a.local_sign_in, .local = why == null, .notLocal = why, .hiddenIsLocal = a.hidden_is_local, .oidcLinked = c.app.linked(me) });
}

pub fn changeSettings(c: *Call) E!Reply {
    try owner(c);
    return c.save(Access.setSignIn, .{try c.take(access.SignInPatch)});
}

// Agents and scripts

pub fn agents(c: *Call) E!Reply {
    try person(c);
    const db = try c.app.boards.db.read(c.r);
    defer c.app.boards.db.done(c.r, db);
    return main.json(c.r, try store.agents(db, c.r, c.v.actor.?.person));
}

pub fn addAgent(c: *Call) E!Reply {
    try person(c);
    return c.save(Access.addAgent, .{try c.take(access.NewAgent)});
}

pub fn changeAgent(c: *Call, id: []const u8) E!Reply {
    try person(c);
    return c.save(Access.changeAgent, .{ id, try c.take(access.AgentPatch) });
}

pub fn disconnect(c: *Call, id: []const u8) E!Reply {
    try person(c);
    return c.save(Access.disconnect, .{id});
}
