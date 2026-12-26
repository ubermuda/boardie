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
    if (!try c.app.guesses.allows(c.r.io, try c.counted())) return main.tooMany(c.r, "Too many attempts. Wait a minute and try again.");
}

/// Refuses agents, scripts, and people let in by the local network setting. What gives or takes
/// away access needs it.
pub fn signedIn(c: *Call) E!void {
    if (c.v.actor) |a| if (a.automated()) return c.r.fail(403, "Only a signed-in person can do this.", .{});
    if (!c.v.signed_in) return c.r.fail(401, "Sign in to change this.", .{});
}

/// Starts a session, and lets the browser keep it.
pub fn begin(c: *Call, s: access.Session) E!void {
    const token = try c.app.access.startSession(c.r, c.session(), s);
    try c.keep(c.app.cookie, token, if (s.owner.len > 0) access.session_time else 3600);
}

pub fn setup(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Credentials);
    try begin(c, .{ .owner = try c.app.access.create(c.r, in.email, in.password) });
    return done;
}

pub fn skip(c: *Call) E!Reply {
    const in: access.Skip = if (c.body.len > 0) try c.take(access.Skip) else .{};
    const local = c.v.not_local == null or (in.hiddenIsLocal and c.v.not_local == .hidden);
    if (!c.v.browser or !local) return c.r.fail(403, "This only works from the local network. Create an account instead.", .{});
    try c.app.access.skip(c.r, in.hiddenIsLocal);
    return done;
}

pub fn signIn(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Credentials);
    try begin(c, .{ .owner = try c.app.access.signIn(c.r, in.email, in.password) });
    return done;
}

pub fn signOut(c: *Call) E!Reply {
    if (c.session().len > 0) {
        try c.app.boards.write(c.r, Access.endSession, .{c.session()});
        try c.keep(c.app.cookie, "", 0);
    }
    return done;
}

pub fn addPassword(c: *Call) E!Reply {
    try slow(c);
    try signedIn(c);
    const in = try c.take(Credentials);
    try begin(c, .{ .owner = try c.app.access.addPassword(c.r, in.email, in.password) });
    return done;
}

pub fn changePassword(c: *Call) E!Reply {
    try slow(c);
    try signedIn(c);
    const in = try c.take(Change);
    try c.app.access.changePassword(c.r, in.current, in.password, in.pauseAgents);
    try begin(c, .{ .owner = c.v.actor.?.owner });
    return done;
}

pub fn forgot(c: *Call) E!Reply {
    try slow(c);
    _ = try c.take(Forgot);
    return c.r.fail(422, "This install can’t send email. Run “boardie reset-password” on the server instead.", .{});
}

pub fn reset(c: *Call) E!Reply {
    try slow(c);
    const in = try c.take(Reset);
    try c.app.access.reset(c.r, in.token, in.email, in.password, in.pauseAgents);
    return done;
}

pub fn settings(c: *Call) E!Reply {
    try signedIn(c);
    const Settings = struct { email: []const u8, localSignIn: []const u8, local: bool, notLocal: ?network.Reason, hiddenIsLocal: bool, oidcLinked: bool };
    const a = try c.app.access.account(c.r) orelse return c.r.fail(404, "That account doesn’t exist.", .{});
    var why = c.app.network.notLocal(c.visit);
    if (why == .hidden and a.hidden_is_local) why = null;
    return main.json(c.r, Settings{ .email = a.email, .localSignIn = a.local_sign_in, .local = why == null, .notLocal = why, .hiddenIsLocal = a.hidden_is_local, .oidcLinked = c.app.linked(a) });
}

pub fn changeSettings(c: *Call) E!Reply {
    try signedIn(c);
    try c.app.boards.write(c.r, Access.setSignIn, .{try c.take(access.SignInPatch)});
    return done;
}

// Agents and scripts

pub fn agents(c: *Call) E!Reply {
    try signedIn(c);
    const db = try c.app.boards.db.read(c.r);
    defer c.app.boards.db.done(c.r, db);
    return main.json(c.r, try store.agents(db, c.r, c.v.actor.?.owner));
}

pub fn addAgent(c: *Call) E!Reply {
    try signedIn(c);
    return c.save(Access.addAgent, .{try c.take(access.NewAgent)});
}

pub fn changeAgent(c: *Call, id: []const u8) E!Reply {
    try signedIn(c);
    return c.save(Access.changeAgent, .{ id, try c.take(access.AgentPatch) });
}

pub fn disconnect(c: *Call, id: []const u8) E!Reply {
    try signedIn(c);
    return c.save(Access.disconnect, .{id});
}
