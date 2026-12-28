//! Which browsers are really somebody's. Where nobody signs in, anyone can pick a name from the list.
//! So it matters how a browser became somebody: one that added them, came in with their invite, or
//! signed in is trusted, and may add their first password. Any other has to ask the owner.
const std = @import("std");
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const access = @import("access.zig");
const R = *rules.Request;
const C = *store.Connection;
const E = rules.Request.Error;
const Tx = @import("boards.zig").Tx;
const State = store.Browser.State;

/// How long a browser stays somebody without another visit to pick who it is.
const browser_time = 180 * 86_400;
const ask_time = 7 * 86_400;

fn ago(r: R, seconds: i64) m.Time {
    return .{ .us = r.now().us - seconds * 1_000_000 };
}

fn all(c: C, r: R) E![]store.Browser {
    return store.browsers(c, r, ago(r, browser_time));
}

/// Whether the session of this request, as this person, has ended since it came in. Somebody can get a
/// way to sign in while a request is under way, and then it isn't known to be theirs any more.
pub fn ended(r: R, p: store.Person) bool {
    return eql(u8, r.browser.person, p.ref.id) and r.browser.round != p.round;
}

/// What this browser is to a person, or nothing when it only picked them. Whoever can sign in had to,
/// so there it is always trusted.
pub fn standing(c: C, r: R, p: store.Person) E!?State {
    if (ended(r, p)) return null;
    if (p.canSignIn()) return .trusted;
    if (r.browser.key.len == 0) return null;
    for (try all(c, r)) |b| if (eql(u8, b.key, r.browser.key) and eql(u8, b.person, p.ref.id)) return b.state;
    return null;
}

pub fn trusts(c: C, r: R, p: store.Person) E!bool {
    return try standing(c, r, p) == .trusted;
}

/// Refuses a browser that only picked the person.
pub fn mustKnow(c: C, r: R, p: store.Person) E!void {
    if (!try trusts(c, r, p)) return r.fail(403, "This browser only picked the name {s}, so the owner has to allow this first.", .{p.ref.name});
}

/// For what lets somebody in as another person. Somebody who only picked the owner's name can't do
/// it. The caller has seen that it is the owner.
pub fn mustKnowOwner(c: C, r: R, owner: m.Id) E!void {
    if (!try trusts(c, r, try store.thePerson(c, r, owner))) return r.fail(403, "This browser only picked your name. Do this in the one where you set up Boardie.", .{});
}

fn save(t: *Tx, person: m.Id, state: State) E!void {
    const r = t.r;
    if (r.browser.key.len == 0) return;
    const b: store.Browser = .{ .id = try r.newId(), .key = r.browser.key, .name = try nameOf(r.a, r.browser.agent), .person = person, .state = state, .at = r.now() };
    try store.saveBrowser(t.c, r, b, ago(r, browser_time));
}

/// Remembers that this browser is really the person's. The caller has just seen why.
pub fn trust(t: *Tx, p: store.Person) E!void {
    if (!p.canSignIn()) try save(t, p.ref.id, .trusted);
}

/// A visit by a browser that says who it is. A trusted one stays so for longer.
pub fn picked(t: *Tx, p: store.Person) E!void {
    if (try trusts(t.c, t.r, p)) try trust(t, p);
}

/// Trusts this browser when no other is trusted yet.
pub fn claim(t: *Tx, p: store.Person) E!void {
    for (try all(t.c, t.r)) |b| if (b.state == .trusted and eql(u8, b.person, p.ref.id)) return;
    try trust(t, p);
}

/// The person whose trusted browser this is, when they can't sign in yet. With several, it is the one
/// who was here last.
pub fn remembered(c: C, r: R) E!?store.Person {
    if (r.browser.key.len == 0) return null;
    var last: ?m.Id = null;
    for (try all(c, r)) |b| {
        if (b.state == .trusted and eql(u8, b.key, r.browser.key)) last = b.person;
    }
    const p = try store.findPerson(c, r, last orelse return null) orelse return null;
    return if (p.canSignIn()) null else p;
}

/// Asks to trust this browser as the actor.
pub fn ask(t: *Tx) E!void {
    if (t.actor.automated()) return t.r.fail(403, "Only a person can do this.", .{});
    const a = try access.Access.open(t);
    const p = try store.thePerson(t.c, t.r, t.actor.person);
    if (try standing(t.c, t.r, p)) |is| if (is != .refused) return;
    try save(t, p.ref.id, .asking);
    try tellOwner(t, a, "person.asked", p.ref.id);
}

/// Makes the owner's open pages look again at who asks.
fn tellOwner(t: *Tx, a: store.Account, event: []const u8, person: m.Id) E!void {
    var w = t.begin(event);
    w.to = &.{a.owner};
    try w.gone("asking", person);
    try w.save();
}

/// The browsers that wait for an answer. Only a trusted browser of the owner gets them.
pub fn asks(c: C, r: R, owner: m.Id) E![]store.Browser {
    try mustKnowOwner(c, r, owner);
    const since = ago(r, ask_time);
    const people = try store.people(c, r, owner);
    var out: std.ArrayList(store.Browser) = .empty;
    for (try all(c, r)) |b| if (b.state == .asking and b.at.us > since.us) {
        for (people) |p| if (eql(u8, p.ref.id, b.person)) try out.append(r.a, b);
    };
    return out.items;
}

/// Lets a browser add the first password of the person it picked, or not. The caller has seen that it
/// is the owner who answers.
pub fn answer(t: *Tx, id: []const u8, allow: bool) E!void {
    const a = try access.Access.open(t);
    const clean = try rules.clean(t.r.a, id);
    var b = for (try asks(t.c, t.r, a.owner)) |b| {
        if (eql(u8, b.id, clean)) break b;
    } else return t.r.fail(404, "Nobody is waiting for this answer any more.", .{});
    b.state = if (allow) .trusted else .refused;
    b.at = t.r.now();
    try store.saveBrowser(t.c, t.r, b, ago(t.r, browser_time));
    try tellOwner(t, a, "person.answered", b.person);
}

/// Those with a browser that can add their first password.
pub fn trustedPeople(c: C, r: R) E![]const m.Id {
    var out: std.ArrayList(m.Id) = .empty;
    for (try all(c, r)) |b| if (b.state == .trusted) try out.append(r.a, b.person);
    return out.items;
}

/// Says which browser it is in words. Others may claim to be any, so it is only a hint.
fn nameOf(a: std.mem.Allocator, agent: []const u8) std.mem.Allocator.Error![]const u8 {
    // Most name the others too, so the order matters.
    const name = first(agent, &.{ .{ "Edg", "Edge" }, .{ "OPR/", "Opera" }, .{ "SamsungBrowser", "Samsung Internet" }, .{ "Firefox", "Firefox" }, .{ "FxiOS", "Firefox" }, .{ "CriOS", "Chrome" }, .{ "Chrome", "Chrome" }, .{ "Safari", "Safari" } }) orelse "A browser";
    const on = first(agent, &.{ .{ "iPhone", "iPhone" }, .{ "iPad", "iPad" }, .{ "Android", "Android" }, .{ "CrOS", "ChromeOS" }, .{ "Windows", "Windows" }, .{ "Macintosh", "Mac" }, .{ "Linux", "Linux" } }) orelse return name;
    return std.fmt.allocPrint(a, "{s} on {s}", .{ name, on });
}

fn first(agent: []const u8, names: []const [2][]const u8) ?[]const u8 {
    for (names) |n| if (std.mem.find(u8, agent, n[0]) != null) return n[1];
    return null;
}

test nameOf {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{
        .{ "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0", "Firefox on Windows" },
        .{ "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/150.0 Mobile/15E148 Safari/604.1", "Chrome on iPhone" },
        .{ "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0 Safari/537.36 Edg/150.0", "Edge on Mac" },
        .{ "curl/8", "A browser" },
        .{ "", "A browser" },
    }) |x| try std.testing.expectEqualStrings(x[1], try nameOf(arena.allocator(), x[0]));
}
