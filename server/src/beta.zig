//! What only a hosted Boardie in beta needs: a number of seats for the whole server, a number of invites for
//! each person, and a waiting list. Everything of it is here, also its SQL, and the rest only knows it as an
//! access.Door. Nothing here applies without several teams. See ADR-023 and
//! ADR-025. Whoever runs the beta invites those on the list with the separate admin program.
const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const access = @import("access.zig");
const boards = @import("boards.zig");
const stream = @import("stream.zig");
const live = @import("live.zig");
const lobby = @import("lobby.zig");
const mail = @import("mail.zig");
const oidc = @import("oidc.zig");
const signin = @import("signin.zig");
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;
const eql = std.mem.eql;
const R = *rules.Request;
const C = *store.Connection;
const E = rules.Request.Error;

/// How many people fit on the server, how many are in, and how many more have an invite that still works.
/// Both take a seat.
pub const Seats = struct {
    total: i64,
    in: i64,
    invited: i64,

    /// Never below 0, also when there are more people than seats, because the total was lowered.
    pub fn left(s: Seats) i64 {
        return @max(0, s.total - s.in - s.invited);
    }
};

/// The owner of what is about all teams. Nobody has this ID.
const everyone = "00000000-0000-0000-0000-000000000000";
const seats_changed = "seats.changed";
const no_limit = "This Boardie has no limit on how many people can come in.";

const live_path = "/api/v1/seats/live";

/// Whether an address says how many seats there are.
pub fn tells(path: []const u8) bool {
    return eql(u8, path, live_path) or eql(u8, path, "/api/v1/seats");
}

/// How long a seat is kept after an invite ran out, for whoever is coming in with it at that moment.
/// Otherwise somebody else could get the same seat.
const late = std.time.us_per_min;

/// Nothing when there is no limit.
fn count(c: C, r: R) E!?Seats {
    return c.maybe(r, Seats,
        \\SELECT CAST(total AS bigint),
        \\  (SELECT count(*) FROM people WHERE removed_at IS NULL AND (password_hash <> '' OR oidc_subject <> '')),
        \\  (SELECT count(*) FROM people WHERE removed_at IS NULL AND password_hash = '' AND oidc_subject = '' AND invite_until > ?1)
        \\FROM seats
    , .{m.Time{ .us = r.now().us - late }});
}

/// A new number of seats: none is no limit, and more is added to those from before.
pub const Change = union(enum) {
    none,
    to: i64,
    more: i64,
    /// The admin page can set the first limit or raise it, under the same lock.
    add: i64,

    /// What somebody typed, such as 150, +50, or none.
    pub fn parse(s: []const u8) ?Change {
        if (eql(u8, s, "none")) return .none;
        const digits = std.mem.cutPrefix(u8, s, "+") orelse s;
        for (digits) |c| if (!std.ascii.isDigit(c)) return null;
        const n = std.fmt.parseInt(i32, digits, 10) catch return null;
        return if (digits.len < s.len) .{ .more = n } else .{ .to = n };
    }

    test parse {
        const t = std.testing;
        try t.expectEqual(Change.none, Change.parse("none"));
        try t.expectEqual(Change{ .to = 150 }, Change.parse("150"));
        try t.expectEqual(Change{ .more = 50 }, Change.parse("+50"));
        for ([_][]const u8{ "", "+", "-1", "++1", "1_0", "1.5", "2147483648", "all" }) |s| try t.expectEqual(null, Change.parse(s));
    }
};

pub const Beta = struct {
    b: *boards.Boards,
    teams: bool,
    /// How many people each person on a team can invite. With 0, only its owner can, and as many as they like.
    each: u32,
    watch: Watch = .{},
    /// Makes what only an email about the waiting list has.
    list: [32]u8 = undefined,
    /// The emails about it, for each address and for all.
    mails: access.Tally = .{ .every = 24 * 60 * 60 },
    mailer: ?*const mail.Mailer = null,

    pub fn door(x: *const Beta) ?access.Door {
        if (!x.teams) return null;
        return .{ .of = x, .take = take, .invites = x.each > 0, .left = left, .came = came, .team_left = moved };
    }

    /// Gives a seat to somebody who is invited with the rest of the transaction. Until that ends, whoever
    /// invites somebody in another team waits here, so two of them can't take the last seat.
    fn take(t: *boards.Tx) E!void {
        try store.lockTeam(t.c, t.r, everyone);
        const s = try count(t.c, t.r) orelse return;
        if (s.left() == 0) return t.r.fail(409, "There are no spots left on this Boardie right now.", .{});
        try moved(t);
    }

    /// Says that there may be another number of seats, or that others are left.
    fn moved(t: *boards.Tx) E!void {
        const r = t.r;
        const seq, const at = .{ try store.nextSeq(t.c, r, everyone), r.now() };
        const none: []const u8 = "";
        const payload = try rules.json(r.a, .{ .seq = seq, .type = seats_changed, .at = at, .actor = .{ .name = none, .automated = false }, .changes = &[0]m.Change{} });
        try store.insertEvent(t.c, r, everyone, seq, payload, at);
        try t.said.append(r.a, .{ .about = .{ .owner = everyone, .seq = seq, .type = seats_changed }, .payload = payload, .happened = .{ .type = seats_changed, .at = at, .who = none, .card = none, .board = none } });
    }

    fn left(of: *const anyopaque, r: R, invited: usize) E!void {
        const x: *const Beta = @ptrCast(@alignCast(of));
        if (x.each == 0 or invited < x.each) return;
        if (x.each == 1) return r.fail(409, "You can invite one person, and you already did.", .{});
        return r.fail(409, "You can invite {d} people, and you already did.", .{x.each});
    }

    pub fn seats(x: *Beta, r: R) E!?Seats {
        if (!x.teams) return null;
        const c = try x.b.db.read(r);
        defer x.b.db.done(r, c);
        return count(c, r);
    }

    /// Nobody who is in has to leave, and invites that were sent still work.
    pub fn setSeats(x: *Beta, r: R, to: Change) E!void {
        if (!x.teams) return r.fail(422, "This Boardie is for one team. Seats are for several, with BOARDIE_TEAMS=true.", .{});
        return x.b.write(r, putSeats, .{to});
    }

    fn putSeats(t: *boards.Tx, to: Change) E!void {
        const c, const r = .{ t.c, t.r };
        try store.lockTeam(c, r, everyone);
        const total = switch (to) {
            .none => null,
            .to => |n| n,
            .add => |n| add: {
                const total = n + if (try count(c, r)) |s| s.total else 0;
                if (total > 1_000_000) return r.fail(422, "There can’t be more than 1000000 seats.", .{});
                break :add total;
            },
            .more => |n| n + (try count(c, r) orelse return r.fail(422, "there is no limit to add to, so give the number of seats, such as 150", .{})).total,
        };
        if (total) |n| {
            if (n > std.math.maxInt(i32)) return r.fail(422, wrong_number, .{});
            _ = try c.run(r, "INSERT INTO seats (total) VALUES (?1) ON CONFLICT (only_one) DO UPDATE SET total = excluded.total", .{n});
        } else _ = try c.run(r, "DELETE FROM seats", .{});
        try moved(t);
    }

    // The waiting list. Anybody can leave an email address to get a spot later. It isn't kept before somebody has
    // opened the link that is sent there, so nobody can put others on the list. Being on it takes no seat.

    const no_list = "This Boardie has no waiting list.";
    const day = 86_400;
    const confirm_time = 7 * day;
    /// As the privacy policy says.
    const keep_waiting = 365 * day;
    /// Emails a day.
    const most_to_address = 3;
    const most_to_all = 2000;

    /// Counts an email to an address, unless that is too many today.
    fn may(x: *Beta, r: R, email: []const u8) E!void {
        const gpa = x.b.db.gpa;
        const crowd = "Too many people are signing up today. Try again tomorrow.";
        if (try x.mails.count(gpa, r, "", 0) >= most_to_all) return r.fail(429, crowd, .{});
        if (try x.mails.count(gpa, r, try access.Access.mailbox(r, email), 1) > most_to_address) return r.fail(429, "Too many emails were sent to this address. Try again tomorrow.", .{});
        if (try x.mails.count(gpa, r, "", 1) > most_to_all) return r.fail(429, crowd, .{});
    }

    /// What only an email to this address has. It is made from what it is for, so there is nothing to keep.
    fn sign(x: *const Beta, r: R, what: []const u8, email: []const u8) E![]const u8 {
        var made: [Hmac.mac_length]u8 = undefined;
        Hmac.create(&made, try r.print("{s}\n{s}", .{ what, email }), &x.list);
        return access.encoded(r, made[0..18]);
    }

    fn check(x: *const Beta, r: R, what: []const u8, email: []const u8, code: []const u8) E!void {
        const right = try x.sign(r, what, email);
        if (code.len != 24 or !std.crypto.timing_safe.eql([24]u8, right[0..24].*, code[0..24].*)) return r.fail(422, "This link is incomplete. Open the whole link from the email.", .{});
    }

    /// Leads to a page with what the email proves after the #, which stays in the browser.
    fn link(r: R, home: []const u8, path: []const u8, email: []const u8, code: []const u8) E![]const u8 {
        return r.print("{s}{s}#code={s}&email={s}", .{ home, path, code, try oidc.escaped(r, email) });
    }

    const Waiting = struct { id: m.Id };

    fn waiting(c: C, r: R, email: []const u8) E!?Waiting {
        return c.maybe(r, Waiting, "SELECT id FROM waiting WHERE lower(email) = lower(?1)", .{email});
    }

    /// Sends a link to put an address on the list. It says the same for every address: only the email tells
    /// whether somebody is on the list or uses Boardie already.
    fn ask(x: *Beta, r: R, given: []const u8) E!void {
        // There is a list as long as the number of seats is limited.
        if (try x.seats(r) == null) return r.fail(404, no_list, .{});
        const email = try access.cleanEmail(r, given);
        try x.may(r, email);
        const mailer = x.mailer.?; // teams need one
        const uses, const on_it = found: {
            const c = try x.b.db.read(r);
            defer x.b.db.done(r, c);
            break :found .{ try access.Access.uses(c, r, email), try waiting(c, r, email) != null };
        };
        const other = "Take me off the list";
        const leave = try link(r, mailer.home, "/waiting/leave", email, try x.sign(r, "leave", email));
        const until = Io.Clock.real.now(r.io).toSeconds() + confirm_time;
        const e: mail.Email = if (uses) .{
            .subject = "You already use this address",
            .text = "Somebody asked for a spot on Boardie with this email address, but you already sign in with it.",
            .button = "Sign in",
            .link = try r.print("{s}/sign-in", .{mailer.home}),
            .note = "If this wasn’t you, you can ignore this email.",
        } else if (on_it) .{
            .subject = "You’re already on the waiting list",
            .text = "You don’t need to do anything. We’ll email you when there is a spot for you on Boardie.",
            .note = "If you don’t want one any more, use the link below.",
            .other = other,
            .other_link = leave,
        } else .{
            .subject = "Confirm your email address",
            .text = "You asked for a spot on Boardie. Confirm that this address is yours, and we’ll email you when there is one.",
            .button = "Put me on the list",
            .link = try link(r, mailer.home, "/waiting", email, try r.print("{d}.{s}", .{ until, try x.sign(r, try r.print("join {d}", .{until}), email) })),
            .note = "The button works for 7 days. If you didn’t ask for this, you can ignore this email. We don’t keep your address then.",
            .other = other,
            .other_link = leave,
        };
        mailer.send(x.b.db.gpa, r.io, email, e, 20) catch |why| {
            std.log.err("sending an email for the waiting list failed: {t}", .{why});
            return r.fail(424, access.Access.not_sent, .{});
        };
    }

    /// Puts an address on the list with the code from the email.
    fn confirm(t: *boards.Tx, x: *const Beta, email: []const u8, given: []const u8) E!void {
        const c, const r = .{ t.c, t.r };
        const dot = std.mem.findScalar(u8, given, '.') orelse given.len;
        const until = given[0..dot];
        try x.check(r, try r.print("join {s}", .{until}), email, given[@min(dot + 1, given.len)..]);
        const at = std.fmt.parseInt(i64, until, 10) catch 0;
        if (Io.Clock.real.now(r.io).toSeconds() > at) return r.fail(422, "This link has expired. Ask for a spot again to get a new one.", .{});
        if (try access.Access.uses(c, r, email)) return; // they came in since
        _ = try c.run(r, "INSERT INTO waiting (id, email, at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING", .{ try r.newId(), email, r.now() });
    }

    /// Takes an address off the list, with the code that every email about the list has. It is fine when it isn't
    /// there any more.
    fn leaveList(t: *boards.Tx, x: *const Beta, email: []const u8, code: []const u8) E!void {
        try x.check(t.r, "leave", email, code);
        try came(t, email);
    }

    /// Takes somebody off the list who doesn't need it any more, also when somebody else invited them.
    pub fn came(t: *boards.Tx, email: []const u8) E!void {
        const w = try waiting(t.c, t.r, email) orelse return;
        _ = try t.c.run(t.r, "DELETE FROM waiting WHERE id = ?1", .{w.id});
    }

    /// Forgets addresses that were on the list for a year.
    pub fn tidy(t: *boards.Tx) E!void {
        _ = try t.c.run(t.r, "DELETE FROM waiting WHERE at < ?1", .{m.Time{ .us = t.r.now().us - keep_waiting * std.time.us_per_s }});
    }

    /// Begins to tell those who follow the seats. most is how many connections there can be.
    pub fn start(x: *Beta, app: *main.App, all: *Io.Group, most: usize) !void {
        const w = &x.watch;
        const poll = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        if (linux.errno(poll) != .SUCCESS) return error.SystemResources;
        const bell = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(bell) != .SUCCESS) return error.SystemResources;
        w.* = .{ .app = app, .poll = @intCast(poll), .bell = @intCast(bell), .most = most };
        try w.control(linux.EPOLL.CTL_ADD, w.bell, null);
        x.b.hub.also = .{ .of = w, .hear = Watch.hear };
        try all.concurrent(app.io, Watch.run, .{w});
    }
};

pub const wrong_number = "give the number of seats, such as 150, +50 for that many more, or none for no limit";

/// What anybody may know about how full a server is.
fn told(s: Seats) struct { seats: i64, left: i64 } {
    return .{ .seats = s.total, .left = s.left() };
}

pub fn get(c: *main.Call) E!main.Reply {
    return main.json(c.r, told(try c.app.beta.seats(c.r) orelse return c.r.fail(404, no_limit, .{})));
}

/// Where a page on another site can ask for a spot.
pub const waiting_list = "/api/v1/waiting";

const done: main.Reply = .{ .status = 204 };

pub fn askForSeat(c: *main.Call) E!main.Reply {
    try c.app.sign_ups.check(c.r, try c.attempts(), "Too many attempts. Try again in an hour.");
    const in = try c.take(struct { email: []const u8 });
    try signin.short(c, in.email, 254);
    try c.app.beta.ask(c.r, in.email);
    return done;
}

const FromEmail = struct { email: []const u8, code: []const u8 };

pub fn joinList(c: *main.Call) E!main.Reply {
    return fromEmail(c, Beta.confirm);
}

pub fn leaveList(c: *main.Call) E!main.Reply {
    return fromEmail(c, Beta.leaveList);
}

fn fromEmail(c: *main.Call, comptime f: fn (*boards.Tx, *const Beta, []const u8, []const u8) E!void) E!main.Reply {
    const in = try c.take(FromEmail);
    try signin.short(c, in.email, 254);
    try signin.short(c, in.code, 100);
    if (!c.app.config.teams) return c.r.fail(404, Beta.no_list, .{});
    try c.app.boards.write(c.r, f, .{ &c.app.beta, in.email, in.code });
    return done;
}

/// Those who follow the seats. One thread tells all of them, and counts once for all, only while somebody
/// follows. What it says is short, so whoever doesn't take it at once has left.
pub const Watch = struct {
    /// The most that can follow, and from one address.
    pub const crowd = 1000;
    const most_each = 20;
    /// The least time between two counts, in ms.
    const gap = 100;

    app: *main.App = undefined,
    poll: i32 = -1,
    bell: i32 = -1,
    most: usize = 0,
    /// Whether the last count may be old.
    changed: std.atomic.Value(bool) = .init(false),
    /// Those who have a place, by their address, also while they aren't told anything yet.
    places: std.AutoHashMapUnmanaged([32]u8, u32) = .empty,
    taken: usize = 0,
    fresh: std.ArrayList(*Follower) = .empty,
    lock: Io.Mutex = .init,
    /// Only for the thread.
    all: std.ArrayList(*Follower) = .empty,

    const Follower = struct {
        key: [32]u8,
        socket: Io.net.Stream = undefined,
        at: usize = 0,
        knows: ?Seats = null,
    };

    /// Something was saved, here or by another server. Those only say that it is something.
    fn hear(of: *anyopaque, about: ?live.About) void {
        const w: *Watch = @ptrCast(@alignCast(of));
        if (about) |a| if (a.type.len > 0) {
            if (!eql(u8, a.type, "person.removed") and !eql(u8, a.type, seats_changed)) return;
        };
        if (!w.changed.swap(true, .acq_rel)) w.ring();
    }

    fn ring(w: *Watch) void {
        const one: u64 = 1;
        _ = linux.write(w.bell, std.mem.asBytes(&one), 8);
    }

    /// A place for somebody who wants to follow.
    fn enter(w: *Watch, r: R, who: []const u8) E!*Follower {
        const gpa = w.app.gpa;
        const f = try gpa.create(Follower);
        errdefer gpa.destroy(f);
        f.* = .{ .key = access.hash(who) };
        w.lock.lockUncancelable(r.io);
        defer w.lock.unlock(r.io);
        const its = w.places.get(f.key) orelse 0;
        if (its >= most_each) return r.fail(429, "You’re following the changes in too many places already. Close some of them.", .{});
        if (w.taken >= w.most) return r.fail(503, "Too many people are watching the spots. Ask for them once instead.", .{});
        try w.fresh.ensureTotalCapacity(gpa, w.taken + 1);
        try w.places.put(gpa, f.key, its + 1);
        w.taken += 1;
        return f;
    }

    fn leave(w: *Watch, f: *Follower) void {
        w.lock.lockUncancelable(w.app.io);
        defer w.lock.unlock(w.app.io);
        const its = w.places.getPtr(f.key).?;
        its.* -= 1;
        if (its.* == 0) _ = w.places.remove(f.key);
        w.taken -= 1;
        w.app.gpa.destroy(f);
    }

    /// Lets somebody follow, who was found to be within all other limits.
    pub fn follow(w: *Watch, c: *main.Call) E!*Follower {
        if (c.v.failed) return main.App.stranger(c.r);
        _ = try c.app.beta.seats(c.r) orelse return c.r.fail(404, no_limit, .{});
        return w.enter(c.r, try c.app.counted(c.r, c.h, c.visit));
    }

    /// The beginning of the answer, still by the thread of the connection, which gives the socket away then.
    pub fn greet(w: *Watch, f: *Follower, r: R, http: *std.http.Server.Request, safe: []const std.http.Header, from: *lobby.Connection) !void {
        errdefer w.leave(f);
        try r.header("content-type", "text/event-stream");
        try r.header("x-accel-buffering", "no");
        _ = try http.respondStreaming(&.{}, .{ .respond_options = .{ .extra_headers = try std.mem.concat(r.a, std.http.Header, &.{ safe, r.headers.items }) } });
        try http.server.out.flush();
        if (from.rest.items.len > from.sent) return error.WriteFailed;
        f.socket = from.stream;
        std.posix.setsockopt(f.socket.socket.handle, std.posix.IPPROTO.TCP, linux.TCP.USER_TIMEOUT, std.mem.asBytes(&@as(c_int, 60_000))) catch {};
        w.lock.lockUncancelable(r.io);
        defer w.lock.unlock(r.io);
        w.fresh.appendAssumeCapacity(f);
        w.ring();
    }

    fn control(w: *Watch, what: u32, fd: i32, f: ?*Follower) !void {
        var e: linux.epoll_event = .{ .events = linux.EPOLL.IN | linux.EPOLL.RDHUP, .data = .{ .ptr = @intFromPtr(f) } };
        if (linux.errno(linux.epoll_ctl(w.poll, what, fd, &e)) != .SUCCESS) return error.SystemResources;
    }

    fn run(w: *Watch) void {
        const io = w.app.io;
        var last: ?Seats = null;
        // When it counted, and when it told everybody something, in ms.
        var at: i64 = 0;
        var said: i64 = 0;
        while (true) {
            const beat = w.app.heartbeat.toMilliseconds();
            const due = @min(at + if (w.changed.load(.acquire)) @min(gap, beat) else beat, said + beat);
            var events: [64]linux.epoll_event = undefined;
            const n = linux.epoll_wait(w.poll, &events, events.len, if (w.all.items.len == 0) -1 else @intCast(std.math.clamp(due - now(io), 0, std.time.ms_per_min)));
            if (linux.errno(n) != .SUCCESS) continue;
            for (events[0..n]) |e| {
                const f: *Follower = @ptrFromInt(if (e.data.ptr == 0) {
                    var rung: u64 = 0;
                    _ = linux.read(w.bell, std.mem.asBytes(&rung), 8);
                    continue;
                } else e.data.ptr);
                if (stream.gone(f.socket)) w.end(f);
            }
            w.welcome();
            if (w.all.items.len == 0) continue;

            const time = now(io);
            const first = last == null;
            var counted = false;
            // "boardie seats" is another program, and with SQLite its changes aren't heard. So it also counts
            // when the last time is long ago, also for invites that ran out.
            if (first or time - at >= beat or (w.changed.load(.acquire) and time - at >= gap)) {
                w.changed.store(false, .release);
                last = w.look() catch null;
                at = time;
                counted = true;
            }
            const is = last orelse {
                // There is no limit any more. Whoever asks again is told so.
                while (w.all.items.len > 0) {
                    const f = w.all.items[w.all.items.len - 1];
                    _ = stream.put(f.socket, "0\r\n\r\n") catch {};
                    w.end(f);
                }
                continue;
            };
            // Who is new waits for a count that isn't old.
            if (!counted and w.changed.load(.acquire)) continue;
            const ping = time - said >= beat;
            if (ping) said = time;
            var b: [128]u8 = undefined;
            const text = std.mem.print(&b, "event: seats\ndata: {{\"seats\":{d},\"left\":{d}}}\n\n", .{ is.total, is.left() }) catch unreachable;
            var i = w.all.items.len;
            while (i > 0) {
                i -= 1;
                const f = w.all.items[i];
                if (f.knows == null or f.knows.?.total != is.total or f.knows.?.left() != is.left()) {
                    f.knows = is;
                    w.say(f, text);
                } else if (ping) w.say(f, "event: ping\ndata: {}\n\n");
            }
        }
    }

    /// Takes over those who are new.
    fn welcome(w: *Watch) void {
        while (true) {
            const f = f: {
                w.lock.lockUncancelable(w.app.io);
                defer w.lock.unlock(w.app.io);
                break :f w.fresh.pop() orelse return;
            };
            f.at = w.all.items.len;
            w.all.append(w.app.gpa, f) catch {
                f.socket.close(w.app.io);
                w.leave(f);
                continue;
            };
            w.control(linux.EPOLL.CTL_ADD, f.socket.socket.handle, f) catch w.end(f);
        }
    }

    fn look(w: *Watch) E!?Seats {
        var arena = w.app.takeArena();
        defer w.app.giveArena(arena);
        var r: rules.Request = .{ .io = w.app.io, .a = arena.allocator() };
        return w.app.beta.seats(&r);
    }

    /// They may be gone after this.
    fn say(w: *Watch, f: *Follower, text: []const u8) void {
        var b: [160]u8 = undefined;
        const piece = std.mem.print(&b, "{x}\r\n{s}\r\n", .{ text.len, text }) catch unreachable;
        const sent = stream.put(f.socket, piece) catch 0;
        if (sent < piece.len) w.end(f);
    }

    fn end(w: *Watch, f: *Follower) void {
        _ = w.all.swapRemove(f.at);
        if (f.at < w.all.items.len) w.all.items[f.at].at = f.at;
        f.socket.shutdown(w.app.io, .both) catch {};
        f.socket.close(w.app.io);
        w.leave(f);
    }

    fn now(io: Io) i64 {
        return Io.Clock.awake.now(io).toMilliseconds();
    }
};
