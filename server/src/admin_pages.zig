//! Data for the private pages. Only counts of bytes cross the boundary from boards.
const std = @import("std");
const app = @import("admin.zig");
const Admin = app.Admin;
const rules = @import("rules.zig");
const store = @import("store.zig");
const invites = @import("admin_invites.zig");
const html = @import("admin_html.zig");
const R = *rules.Request;
const S = []const u8;
const E = rules.Request.Error;
const Page = enum { seats, teams, team, health };
const Query = @import("request").Query;
const Time = @import("model.zig").Time;
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

pub fn show(a: *Admin, r: R, page: Page, id: S, q: Query, email: S) E!app.Response {
    var view: html.View = .{ .r = r, .report = try a.health.look(a, r) };
    const status: u16 = if (r.message.len == 0) 200 else if (r.status == 404 or r.status >= 500) r.status else 400;
    render(&view, a, page, id, q, email) catch |err| {
        if (err == error.OutOfMemory) return err;
        view.out.clearRetainingCapacity();
        try view.top(page, "Boardie beta");
        try view.raw("<p><a class=\"btn s\" href=\"/\">Back to the start</a></p>");
        return .{ .status = r.status, .body = try view.finish() };
    };
    return .{ .status = status, .body = try view.finish() };
}

fn render(v: *html.View, a: *Admin, page: Page, id: S, q: Query, email: S) E!void {
    const r = v.r;
    const n = @max(50, app.number(try q.get(r.a, "show")));
    switch (page) {
        .seats => {
            const limits = try a.beta.seats(r);
            const seats = limits orelse @import("beta.zig").Seats{ .total = 0, .in = 0, .invited = 0 };
            const waiting = try invites.waiting(a, r);
            const sent = try invites.invitations(a, r);
            var others = seats.invited;
            for (sent) |i| if (i.until.us > r.now().us) {
                others -|= 1;
            };
            const most = @min(waiting.len, @as(usize, @intCast(seats.left())), 50);
            const count = @min(n, waiting.len);
            try v.top(page, "Seats");
            try v.seats(limits != null, seats, waiting[0..count], waiting.len, most, sent, @max(0, others), if (std.unicode.utf8ValidateSlice(email)) email else "");
        },
        .teams => {
            const search = try q.get(r.a, "find");
            if (!std.unicode.utf8ValidateSlice(search)) return r.fail(400, "Invalid text.", .{});
            const filter = rules.trim(search);
            const all = try teams(a, r, filter, "");
            const count = @min(n, all.found.len);
            const shown = all.found[0..count];
            for (shown) |*t| try t.measure(a, r, false);
            try v.top(page, "Teams");
            try v.teams(a.config, all.total, filter, shown, all.found.len);
        },
        .team => {
            var t = try one(a, r, id);
            try t.measure(a, r, true);
            const title = try r.print("{s}’s team", .{t.first().name});
            try v.top(page, title);
            try v.team(a.config, t, title);
        },
        .health => {
            try v.top(page, "Health");
            try v.health();
        },
    }
}

pub fn find(a: *Admin, r: R, id: S) E!void {
    _ = try one(a, r, id);
}

fn one(a: *Admin, r: R, id: S) E!Team {
    const absent = "There is no such team. It may have been deleted.";
    const clean = try rules.parseId(r.a, id) orelse return r.fail(404, absent, .{});
    if (!eq(clean, id)) return r.fail(404, absent, .{});
    const all = try teams(a, r, "", id);
    if (all.found.len == 0) return r.fail(404, absent, .{});
    return all.found[0];
}

const Person = struct {
    id: S,
    owner: S,
    name: S,
    email: S,
    joined: bool,
    created: Time,
    last: ?Time,
    by: ?S,
    invite_email: S,
    until: ?Time,
    agents: i64,
    agent_seen: ?Time,
};

pub const Team = struct {
    owner: S,
    people: std.ArrayList(Person) = .empty,
    accepted: std.StringHashMapUnmanaged(store.Agreed) = .empty,
    joined: usize = 0,
    agents: i64 = 0,
    last: ?Time = null,
    files: i64 = 0,
    text: i64 = 0,
    pause: ?store.Pause = null,
    matched: bool = false,

    pub fn first(t: Team) Person {
        for (t.people.items) |p| if (eq(p.id, t.owner)) return p;
        return t.people.items[0];
    }
    pub fn by(t: Team, p: Person) S {
        const id = p.by orelse return "You";
        for (t.people.items) |other| if (eq(other.id, id)) return other.name;
        return "Somebody who left";
    }
    fn measure(t: *Team, a: *Admin, r: R, detail: bool) E!void {
        const c = try a.boards.db.read(r);
        defer a.boards.db.done(r, c);
        const files = @import("attachments.zig");
        t.files = try store.filesSize(c, r, t.owner, files.per_file, files.per_preview);
        t.text = try store.teamText(c, r, t.owner, @import("storage.zig").row);
        t.pause = try store.teamPause(c, r, t.owner);
        if (detail and a.config.terms != null) for (t.people.items) |p| {
            if (!p.joined) continue;
            const terms = try store.termsOf(c, r, p.id);
            if (terms.len > 0) try t.accepted.put(r.a, p.id, terms[terms.len - 1]);
        };
    }
    fn seen(t: *Team, when: ?Time) void {
        if (when) |x| if (t.last == null or x.us > t.last.?.us) {
            t.last = x;
        };
    }
};

const Teams = struct { found: []Team, total: usize };

fn teams(a: *Admin, r: R, filter: S, id: S) E!Teams {
    const c = try a.boards.db.read(r);
    defer a.boards.db.done(r, c);
    const sql =
        \\SELECT p.id,p.owner_id,p.name,p.email,(p.password_hash <> '' OR p.oidc_subject <> ''),
        \\ p.created_at,p.last_active_at,p.invited_by,p.invite_email,p.invite_until,
        \\ (SELECT count(*) FROM agents WHERE person_id=p.id),
        \\ (SELECT max(last_active_at) FROM agents WHERE person_id=p.id)
        \\FROM people p WHERE p.removed_at IS NULL
    ;
    const order = " ORDER BY p.created_at, p.id";
    const people = if (id.len == 0) try c.all(r, Person, sql ++ order, .{}) else try c.all(r, Person, sql ++ " AND p.owner_id=?1" ++ order, .{id});
    var positions: std.StringHashMapUnmanaged(usize) = .empty;
    var list: std.ArrayList(Team) = .empty;
    const lower = try rules.lower(r.a, filter);
    for (people) |p| {
        const slot = try positions.getOrPut(r.a, p.owner);
        if (!slot.found_existing) {
            slot.value_ptr.* = list.items.len;
            try list.append(r.a, .{ .owner = p.owner });
        }
        const t = &list.items[slot.value_ptr.*];
        try t.people.append(r.a, p);
        t.agents += p.agents;
        t.joined += @intFromBool(p.joined);
        t.seen(p.last);
        t.seen(p.agent_seen);
        t.matched = t.matched or lower.len == 0 or std.mem.find(u8, try rules.lower(r.a, p.name), lower) != null or std.mem.find(u8, try rules.lower(r.a, p.email), lower) != null;
    }
    var total: usize = 0;
    var n: usize = 0;
    for (list.items) |t| {
        if (t.joined == 0) continue;
        total += 1;
        if (!t.matched) continue;
        list.items[n] = t;
        n += 1;
    }
    return .{ .found = list.items[0..n], .total = total };
}

pub fn command(r: R, email: S, owner: S) E!S {
    var plain = email.len > 0 and std.ascii.isAlphanumeric(email[0]);
    for (email) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, "._+@-", ch) == null) {
        plain = false;
    };
    return r.print("boardie delete-team {s}", .{if (plain) email else owner});
}
pub fn mb(n: i64) i64 {
    return @divTrunc(n + (1 << 20) - 1, 1 << 20);
}
pub fn percent(n: i64, most: u32) i64 {
    if (most == 0) return 0;
    return std.math.clamp(@divTrunc(n * 100, @as(i64, most) << 20), 1, 100);
}
pub fn size(r: R, n: i64) E!S {
    if (n >= 10 << 30) return r.print("{d} GB", .{n >> 30});
    if (n >= 1 << 30) return r.print("{d:.1} GB", .{@as(f64, @floatFromInt(n)) / (1 << 30)});
    return r.print("{d} MB", .{mb(n)});
}

const Date = [3]c_int;
extern fn admin_day(when: i64, offset: c_int, date: *Date) void;
pub fn day(r: R, when: ?Time, sentence: bool) E!S {
    const x = when orelse return if (sentence) "never" else "Never";
    const now = @divFloor(r.now().us, 1000000);
    var then: Date = undefined;
    var today: Date = undefined;
    admin_day(now, 0, &today);
    admin_day(@divFloor(x.us, 1000000), 0, &then);
    if (std.meta.eql(then, today)) return if (sentence) "today" else "Today";
    var yesterday: Date = undefined;
    admin_day(now, -1, &yesterday);
    if (std.meta.eql(then, yesterday)) return if (sentence) "yesterday" else "Yesterday";
    const months = [_]S{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    const name = months[@intCast(then[1])];
    if (then[0] != today[0]) return r.print("{s} {d}, {d}", .{ name, then[2], then[0] });
    return r.print("{s} {d}", .{ name, then[2] });
}
