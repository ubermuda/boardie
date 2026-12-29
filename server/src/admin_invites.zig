//! Invitations to a new team, from an address or the waiting list. Only the separate
//! admin program imports this. The server's door gives out seats under a lock.
const std = @import("std");
const Admin = @import("admin.zig").Admin;
const rules = @import("rules.zig");
const access = @import("access.zig");
const Access = access.Access;
const store = @import("store.zig");
const Tx = @import("boards.zig").Tx;
const Time = @import("model.zig").Time;
const S = []const u8;
const R = *rules.Request;
const E = rules.Request.Error;
const gpa = std.heap.smp_allocator;
const same = std.ascii.eqlIgnoreCase;
const duration = Access.invite_time * std.time.us_per_s;

pub const Sending = struct {
    lock: std.Io.Mutex = .init,
    // IDs which failed in a batch, until they leave the list or this program stops.
    failed: std.AutoHashMapUnmanaged([36]u8, void) = .empty,
};

pub const Waiting = struct { id: S, email: S, at: Time };
pub const Invitation = struct {
    id: S,
    name: S,
    email: S,
    until: Time,

    pub fn sent(i: Invitation) Time {
        return .{ .us = i.until.us - duration };
    }
};

pub fn waiting(a: *Admin, r: R) E![]Waiting {
    const c = try a.boards.db.read(r);
    defer a.boards.db.done(r, c);
    return c.all(r, Waiting, "SELECT id, email, at FROM waiting ORDER BY at, id", .{});
}

pub fn invitations(a: *Admin, r: R) E![]Invitation {
    const c = try a.boards.db.read(r);
    defer a.boards.db.done(r, c);
    return c.all(r, Invitation,
        \\SELECT id, name, invite_email, invite_until FROM people
        \\WHERE id = owner_id AND removed_at IS NULL AND last_active_at IS NULL
        \\AND password_hash = '' AND oidc_subject = '' AND invite_hash IS NOT NULL ORDER BY created_at, id
    , .{});
}

pub const Action = enum { remove, invite, first, address, again, withdraw };

pub fn change(a: *Admin, r: R, action: Action, given: S, form: @import("request").Query) E!void {
    a.sending.lock.lockUncancelable(r.io);
    defer a.sending.lock.unlock(r.io);
    switch (action) {
        .first => {
            const many = try form.get(r.a, "many");
            const n = @import("admin.zig").number(many);
            if (n < 1 or n > 50) return r.fail(400, "Enter how many people to invite, from 1 to 50.", .{});
            try first(a, r, n);
        },
        .address => try address(a, r, try form.get(r.a, "email"), false),
        .remove => if (try rules.parseId(r.a, given)) |id| try a.boards.write(r, remove, .{id}),
        .invite => {
            for (try waiting(a, r)) |w| {
                if (same(w.id, given)) return address(a, r, w.email, true);
            }
            return r.fail(404, "They aren’t on the waiting list any more.", .{});
        },
        .again, .withdraw => {
            const id = try rules.parseId(r.a, given) orelse return r.fail(404, "That invite doesn’t exist.", .{});
            if (action == .withdraw) return a.boards.write(r, withdraw, .{id});
            try send(a, r, try a.boards.write(r, renew, .{ a, id }), true);
        },
    }
}

fn remove(t: *Tx, id: S) E!void {
    _ = try t.c.run(t.r, "DELETE FROM waiting WHERE id = ?1", .{id});
}

fn address(a: *Admin, r: R, given: S, from_list: bool) E!void {
    if (!std.unicode.utf8ValidateSlice(given)) return r.fail(400, "Enter a valid email address.", .{});
    const email = try access.cleanEmail(r, given);
    const key = try rules.lower(r.a, email);
    for (try invitations(a, r)) |i| {
        if (!std.mem.eql(u8, key, try rules.lower(r.a, i.email))) continue;
        if (!from_list) return r.fail(409, "That address already has an invitation. Send it again instead.", .{});
        try send(a, r, try a.boards.write(r, renew, .{ a, i.id }), true);
        return a.boards.write(r, @import("beta.zig").Beta.came, .{email});
    }
    const invite = try a.boards.write(r, create, .{ a, email });
    try send(a, r, invite, false);
    try a.boards.write(r, @import("beta.zig").Beta.came, .{email});
}

fn create(t: *Tx, a: *Admin, email: S) E!Access.Invited {
    const r = t.r;
    if (try Access.uses(t.c, r, email)) return r.fail(409, "Somebody already uses Boardie with that address.", .{});
    const code, const id = .{ try Access.newInvite(r), try r.newId() };
    const p: store.Person = .{
        .ref = .{ .id = id, .name = "", .color = Access.person_colors[0] },
        .named = false,
        .owner = id,
        .invite_until = .{ .us = r.now().us + duration },
        .invite_email = email,
        .created_at = r.now(),
    };
    try a.access.door.?.take(t);
    try store.insertPerson(t.c, r, p, &access.hash(code));
    return .{ .person = p, .code = code };
}

fn pending(t: *Tx, id: S) E!store.Person {
    try store.lockTeam(t.c, t.r, id);
    const p = try store.thePerson(t.c, t.r, id);
    if (!p.owns() or !p.invited() or p.canSignIn()) return t.r.fail(404, "That invite doesn’t exist.", .{});
    return p;
}

fn renew(t: *Tx, a: *Admin, id: S) E!Access.Invited {
    const p = try pending(t, id);
    const r = t.r;
    if (p.invite_email.len == 0) return r.fail(400, "This invite wasn’t sent by email.", .{});
    const code = try Access.newInvite(r);
    if (p.invite_until.?.us < r.now().us) try a.access.door.?.take(t);
    try store.setInvite(t.c, r, id, &access.hash(code), .{ .us = r.now().us + duration }, p.invite_email);
    return .{ .person = p, .code = code };
}

fn withdraw(t: *Tx, id: S) E!void {
    const p = try pending(t, id);
    t.actor = .of(p);
    try store.deleteInvited(t.c, t.r, id);
    try Access.tellGone(t, p);
}

fn send(a: *Admin, r: R, i: Access.Invited, again: bool) E!void {
    const link = try r.print("{s}/join/{s}", .{ a.config.url, i.code.? });
    a.mailer.send(gpa, r.io, i.person.invite_email, .{
        .subject = "Your spot on Boardie is ready",
        .text = "You can come in now. Set up your boards, and share them with somebody if you like.",
        .button = "Set up your boards",
        .link = link,
        .note = "We hold your spot for 7 days. After that, it goes to somebody else.",
        .other = "I don’t want my spot any more",
        .other_link = try r.print("{s}?no", .{link}),
    }, 20) catch |err| {
        std.log.err("sending an invite failed: {t}", .{err});
        if (again) return r.fail(424, "The email couldn’t be sent, and the link from before stopped working. Send it again later.", .{});
        try a.boards.write(r, withdraw, .{i.person.ref.id});
        return r.fail(424, Access.not_sent, .{});
    };
}

// Try the longest waiting addresses first, putting failures at the back next time.
// No seats left isn't about that address. Three failures may mean the mail server is down.
fn first(a: *Admin, r: R, n: usize) E!void {
    const all = try waiting(a, r);
    var order: std.ArrayList(Waiting) = .empty;
    const failed = &a.sending.failed;
    var kept: @TypeOf(failed.*) = .empty;
    errdefer kept.deinit(gpa);
    for (all) |w| {
        if (failed.contains(w.id[0..36].*)) try kept.put(gpa, w.id[0..36].*, {}) else try order.append(r.a, w);
    }
    for (all) |w| if (kept.contains(w.id[0..36].*)) try order.append(r.a, w);
    failed.deinit(gpa);
    failed.* = kept;
    kept = .empty;
    const asked = order.items[0..@min(n, all.len)];
    var wrong: usize = 0;
    var sent: usize = 0;
    var problem: S = "";
    for (asked) |w| {
        // Only the last problem needs to survive the next address. In particular,
        // don't keep a copy of the current list of invitations for each one.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var item: rules.Request = .{ .a = arena.allocator(), .io = r.io };
        address(a, &item, w.email, true) catch |err| {
            if (err == error.OutOfMemory) return err;
            if (item.status >= 500) return r.fail(item.status, "{s}", .{item.message});
            problem = try r.a.dupe(u8, item.message);
            if (try a.beta.seats(r)) |s| if (s.left() == 0) break;
            try failed.put(gpa, w.id[0..36].*, {});
            wrong += 1;
            if (wrong == 3) break;
            continue;
        };
        sent += 1;
    }
    if (problem.len > 0) return r.fail(409, "{d} of {d} were invited. The last problem was: {s}", .{ sent, asked.len, problem });
}
