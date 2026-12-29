//! The calls for signing in, and for managing agents and scripts.
const std = @import("std");
const eql = std.mem.eql;
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const network = @import("address").network;
const access = @import("access.zig");
const boards = @import("boards.zig");
const browsers = @import("browsers.zig");
const Access = access.Access;
const Call = main.Call;
const Reply = main.Reply;
const E = rules.Request.Error;

const Credentials = struct { email: []const u8, password: []const u8 };
const First = struct { email: []const u8, password: []const u8, emailCode: []const u8 = "", localSignIn: ?access.LocalSignIn = null, hiddenIsLocal: ?bool = null };
const Forgot = struct { email: []const u8 };
const Reset = struct { token: []const u8, email: []const u8 = "", password: []const u8, pauseAgents: bool = false };
const Change = struct { current: []const u8, password: []const u8, pauseAgents: []const m.Id = &.{} };

const done: Reply = .{ .status = 204 };

/// Guessing passwords is slowed down.
pub fn slow(c: *Call) E!void {
    try c.app.guesses.check(c.r, try c.attempts(), "Too many attempts. Wait a minute and try again.");
}

/// Refuses agents and scripts. What gives or takes away access needs it.
pub fn person(c: *Call) E!void {
    const a = c.v.actor orelse return c.r.fail(401, "Sign in first.", .{});
    if (a.automated()) return c.r.fail(403, "Only a person can do this.", .{});
}

/// Who adds a way to sign in, which somebody without one can also do where they don't get in. Whether
/// the browser may is decided later.
pub fn known(c: *Call) E!boards.Actor {
    if (c.v.known) |p| return .of(p);
    try person(c);
    return c.v.actor.?;
}

/// Refuses everyone but the owner. What is about the whole install needs it.
pub fn owner(c: *Call) E!void {
    try person(c);
    if (!c.v.person.?.owns()) return c.r.fail(403, "Only the owner of this Boardie can do this.", .{});
}

/// Lets somebody in. The browser is trusted as this person from then on, so the caller has seen that
/// they are them: they signed in, came with their invite, or are new.
pub fn enter(c: *Call, p: store.Person) E!Reply {
    return enterAs(c, p, browsers.trust);
}

/// Refuses a text of more characters than the description of the API says.
pub fn short(c: *Call, text: []const u8, comptime most: usize) E!void {
    if ((std.unicode.utf8CountCodepoints(text) catch most + 1) > most) return c.r.unfit(422, std.fmt.comptimePrint("expected length <= {d}", .{most}));
}

/// Lets somebody in, unless their email address has to be confirmed first.
pub fn enterConfirmed(c: *Call, p: ?store.Person) E!Reply {
    if (p) |x| _ = try enter(c, x);
    return main.json(c.r, .{ .emailed = p == null });
}

/// Lets somebody in who only said who they are.
pub fn enterPicked(c: *Call, p: store.Person) E!Reply {
    return enterAs(c, p, browsers.picked);
}

fn enterAs(c: *Call, p: store.Person, comptime how: fn (*boards.Tx, store.Person) E!void) E!Reply {
    if (c.r.browser.key.len == 0) c.r.browser.key = try access.secretText(c.r);
    try begin(c, .{ .person = p.ref.id, .round = p.round });
    if (!p.canSignIn()) try c.app.boards.write(c.r, how, .{p});
    try c.app.access.here(c.r, p);
    return done;
}

/// Gives the browser something to go by, if it has nothing yet.
fn nameBrowser(c: *Call) E!void {
    if (c.r.browser.key.len > 0 or c.session().len == 0 or c.h.authorization.len > 0) return;
    c.r.browser.key = try c.app.boards.write(c.r, Access.nameBrowser, .{ c.session(), try access.secretText(c.r) });
}

/// Starts a session, and lets the browser keep it.
pub fn begin(c: *Call, new: access.Session) E!void {
    try c.r.header("cache-control", "no-store, no-cache=\"Set-Cookie\"");
    var s = new;
    s.browser = c.r.browser.key;
    const token = try c.app.access.startSession(c.r, c.session(), s);
    try c.keep(c.app.cookie, token, s.lasts());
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
        // Somebody without a password depends on what the browser goes by.
        if (try c.app.access.remembered(c.r) != null) {
            try begin(c, .{});
            return done;
        }
        try c.app.boards.write(c.r, Access.endSession, .{c.session()});
        try c.keep(c.app.cookie, "", 0);
    }
    try c.r.header("cache-control", "no-store, no-cache=\"Set-Cookie\"");
    return done;
}

pub fn addPassword(c: *Call) E!Reply {
    try slow(c);
    const me = try known(c);
    const in = try c.take(First);
    try short(c, in.emailCode, 20);
    return enterConfirmed(c, try c.app.access.addPassword(c.r, me, in.email, in.emailCode, in.password, .{ .localSignIn = in.localSignIn, .hiddenIsLocal = in.hiddenIsLocal }));
}

/// Asks the owner to trust this browser.
pub fn ask(c: *Call) E!Reply {
    try slow(c);
    const me = try known(c);
    try nameBrowser(c);
    try c.app.boards.change(c.r, me, "", browsers.ask, .{});
    return done;
}

pub fn changeMe(c: *Call) E!Reply {
    const patch = try c.take(Access.FacePatch);
    try nameBrowser(c);
    return c.save(Access.changeMe, .{patch});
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
    // With several teams, it makes no difference.
    const local = why == null and !c.app.config.teams;
    if (c.app.config.teams) why = null;
    return main.json(c.r, Settings{ .email = me.email, .localSignIn = a.local_sign_in, .local = local, .notLocal = why, .hiddenIsLocal = a.hidden_is_local, .oidcLinked = c.app.linked(me) });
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
