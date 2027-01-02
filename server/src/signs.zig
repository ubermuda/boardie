//! Who is busy on which card right now. It is only kept in memory: a sign is worth nothing a few minutes
//! later. Each change to a sign gets a number, so that a stream only looks at the newest ones. A sign that
//! ended stays for a while, for streams that were told of it and don't know yet.
const std = @import("std");
const Io = std.Io;
const eql = std.mem.eql;
const m = @import("model.zig");
const rules = @import("rules.zig");
const live = @import("live.zig");
const Allocator = std.mem.Allocator;

pub const On = enum {
    thinking,
    comment,
    description,
    /// An agent or script works on the card that it has. The others are about what comes next, and end with
    /// that. This one is for the whole job, and is shown next to one of them.
    card,
};

/// How long an agent's sign stays without saying for how long, in seconds.
pub const usual = 300;

/// The longest that a sign stays without being shown again, in seconds.
pub const most = 1800;
/// How long the end of a sign is kept, in ms. A stream that is further behind than this has to start again.
const kept = 60_000;

const Key = [73]u8;

fn keyOf(card: m.Id, who: m.Id, on: On) Key {
    return card[0..36].* ++ who[0..36].* ++ [1]u8{@intFromBool(on == .card)};
}

const Sign = struct {
    board: [36]u8,
    card: [36]u8,
    /// The person, agent, or script that shows it, and the person that they belong to.
    who: [36]u8,
    person: [36]u8,
    on: On,
    ended: bool = false,
    /// The number of its first and its last change.
    first: u64,
    last: u64,
    /// When it was last shown.
    since: m.Time,
    /// When it ends, or when its end is forgotten, in ms.
    until: i64,
    /// The start of what is told, up to the person.
    text: []const u8,
    /// Who was on the board after the last change.
    people: []const [36]u8 = &.{},

    fn print(s: *const Sign, gpa: Allocator, out: *std.ArrayList(u8), ended: bool) Allocator.Error!void {
        const head = "event: working\ndata: ";
        const tail = switch (s.on) {
            .card => if (ended) ",\"on\":\"card\",\"ended\":true}" else ",\"on\":\"card\"}",
            inline else => |on| if (ended) "}" else ",\"on\":\"" ++ @tagName(on) ++ "\"}",
        };
        try out.print(gpa, "{x}\r\n" ++ head ++ "{s}{s}\n\n\r\n", .{ head.len + s.text.len + tail.len + 2, s.text, tail });
    }
};

/// What an event says about those who are busy.
pub const Happened = struct {
    type: []const u8,
    at: m.Time,
    who: m.Id,
    card: m.Id,
    board: m.Id,
    /// Who a card was given to, or empty.
    to: m.Id = "",
    /// Whose access to the board changed, who was removed, and agents that can't change anything any more.
    others: []const m.Id = &.{},

    pub fn of(a: Allocator, e: m.Event) Allocator.Error!Happened {
        var others: std.ArrayList(m.Id) = .empty;
        for (e.changes) |c| {
            const over = if (eql(u8, c.kind, "person")) c.value == null else if (eql(u8, c.kind, "agent")) if (c.value) |v| over: {
                const Agent = struct { readOnly: bool, paused: bool };
                const g = std.json.parseFromSliceLeaky(Agent, a, v.text, .{ .ignore_unknown_fields = true }) catch break :over true;
                break :over g.readOnly or g.paused;
            } else true else eql(u8, c.kind, "member");
            if (over) try others.append(a, c.id);
        }
        return .{ .type = e.type, .at = e.at, .who = e.actor.agentId orelse e.actor.personId orelse "", .card = e.cardId orelse "", .board = e.boardId orelse "", .to = if (e.assignee) |to| to.key() else "", .others = others.items };
    }

    /// Whether what somebody was busy with is there, or they may not be on the card any more.
    fn ends(h: Happened, s: *const Sign) bool {
        const card = eql(u8, h.card, &s.card);
        if (card and (eql(u8, h.type, "card.archived") or eql(u8, h.type, "card.deleted"))) return true;
        const board = eql(u8, h.board, &s.board);
        if (eql(u8, h.type, "board.archived") or eql(u8, h.type, "board.deleted")) return board;
        if (h.board.len == 0 or board) for (h.others) |id| if (eql(u8, id, &s.person) or eql(u8, id, &s.who)) return true;
        // Nothing that is done on the card ends that somebody works on it, only that it isn't theirs any more.
        if (s.on == .card) return card and (eql(u8, h.type, "card.assigned") and !eql(u8, h.to, &s.who) or eql(u8, h.type, "card.moved") and !board);
        // Another change may have been under way when the sign was shown for what comes next.
        if (!card or !eql(u8, h.who, &s.who) or s.since.us > h.at.us) return false;
        return switch (s.on) {
            .thinking => true,
            .comment => eql(u8, h.type, "comment.created"),
            .description => eql(u8, h.type, "card.updated"),
            .card => unreachable,
        };
    }
};

pub const Signs = struct {
    gpa: Allocator,
    hub: *live.Hub,
    lock: Io.Mutex = .init,
    /// The one that changed last comes last.
    all: std.ArrayList(*Sign) = .empty,
    by_key: std.AutoHashMapUnmanaged(Key, *Sign) = .empty,
    /// The number of the last change.
    count: std.atomic.Value(u64) = .init(0),
    /// The number of the last one whose end was forgotten.
    forgotten: u64 = 0,
    /// When the next sign ends or is forgotten, in ms.
    due: std.atomic.Value(i64) = .init(std.math.maxInt(i64)),

    fn now(io: Io) i64 {
        return Io.Clock.awake.now(io).toMilliseconds();
    }

    /// Puts a sign up for some time, or keeps it up for that long from now.
    pub fn show(x: *Signs, r: *rules.Request, card: m.Card, who: m.ActorRef, on: On, seconds: i64) Allocator.Error!void {
        const text = try rules.json(r.a, .{ .cardId = card.id, .boardId = card.boardId, .who = who });
        x.lock.lockUncancelable(r.io);
        defer x.lock.unlock(r.io);
        const person = who.personId.?;
        const id = who.agentId orelse person;
        const until = now(r.io) + seconds * 1000;
        if (on != .card) x.renew(r.io, card.id, id);
        const found = try x.by_key.getOrPut(x.gpa, keyOf(card.id, id, on));
        if (found.found_existing) {
            const s = found.value_ptr.*;
            s.since = r.now();
            s.until = until;
            x.wake(until);
            if (s.on == on and !s.ended) return;
            s.on = on;
            s.ended = false;
            x.number(s);
            return x.sort();
        }
        errdefer x.by_key.removeByPtr(found.key_ptr);
        const s = try x.gpa.create(Sign);
        errdefer x.gpa.destroy(s);
        const own = try x.gpa.dupe(u8, text[0 .. text.len - 1]);
        errdefer x.gpa.free(own);
        const n = x.count.load(.monotonic) + 1;
        s.* = .{ .board = card.boardId[0..36].*, .card = card.id[0..36].*, .who = id[0..36].*, .person = person[0..36].*, .on = on, .first = n, .last = n, .since = r.now(), .until = until, .text = own };
        try x.all.append(x.gpa, s);
        found.value_ptr.* = s;
        x.count.store(n, .release);
        x.wake(until);
        x.hub.ring();
    }

    /// Whoever does something on a card still works on it. The time they asked for doesn't get shorter.
    fn renew(x: *Signs, io: Io, card: m.Id, who: m.Id) void {
        if (card.len < 36 or who.len < 36) return;
        const s = x.by_key.get(keyOf(card, who, .card)) orelse return;
        if (!s.ended) s.until = @max(s.until, now(io) + usual * 1000);
    }

    fn wake(x: *Signs, at: i64) void {
        if (at < x.due.load(.monotonic)) x.due.store(at, .release);
        x.hub.ring();
    }

    /// Gives a sign the next number. The caller sorts them again.
    fn number(x: *Signs, s: *Sign) void {
        s.last = x.count.load(.monotonic) + 1;
        x.count.store(s.last, .release);
    }

    fn sort(x: *Signs) void {
        std.mem.sort(*Sign, x.all.items, {}, struct {
            fn before(_: void, a: *Sign, b: *Sign) bool {
                return a.last < b.last;
            }
        }.before);
        x.hub.ring();
    }

    /// Takes down those that fit.
    fn end(x: *Signs, io: Io, context: anytype, comptime fits: fn (@TypeOf(context), *const Sign) bool) void {
        const time = now(io);
        var some = false;
        for (x.all.items) |s| if (!s.ended and fits(context, s)) {
            s.ended = true;
            s.until = time + kept;
            x.number(s);
            some = true;
        };
        if (!some) return;
        x.wake(time + kept);
        x.sort();
    }

    /// Takes down what somebody shows on a card: one thing, or all without it.
    pub fn stop(x: *Signs, io: Io, card: m.Id, who: m.Id, on: ?On) void {
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        const Which = struct { card: m.Id, who: m.Id, on: ?On };
        x.end(io, Which{ .card = card, .who = who, .on = on }, struct {
            fn fits(w: Which, s: *const Sign) bool {
                return eql(u8, w.card, &s.card) and eql(u8, w.who, &s.who) and (w.on == null or w.on == s.on);
            }
        }.fits);
    }

    /// Takes signs down because of what happened, or keeps them up for longer.
    pub fn heard(x: *Signs, io: Io, h: Happened) void {
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        x.end(io, h, Happened.ends);
        x.renew(io, h.card, h.who);
    }

    /// Ends the signs whose time is over, and forgets those that ended a while ago.
    pub fn tidy(x: *Signs, io: Io) void {
        const time = now(io);
        if (time < x.due.load(.acquire)) return;
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        var left: usize = 0;
        for (x.all.items) |s| {
            if (s.ended and s.until <= time) {
                x.forgotten = @max(x.forgotten, s.last);
                std.debug.assert(x.by_key.remove(keyOf(&s.card, &s.who, s.on)));
                x.gpa.free(s.text);
                x.gpa.free(s.people);
                x.gpa.destroy(s);
                continue;
            }
            x.all.items[left] = s;
            left += 1;
        }
        x.all.shrinkRetainingCapacity(left);
        x.end(io, time, struct {
            fn fits(t: i64, s: *const Sign) bool {
                return s.until <= t;
            }
        }.fits);
        var next: i64 = std.math.maxInt(i64);
        for (x.all.items) |s| next = @min(next, s.until);
        x.due.store(next, .release);
    }

    /// The boards with changes after one number and up to another.
    pub fn changed(x: *Signs, r: *rules.Request, after: u64, upto: u64) Allocator.Error![]const m.Id {
        x.lock.lockUncancelable(r.io);
        defer x.lock.unlock(r.io);
        var out: std.ArrayList(m.Id) = .empty;
        next: for (x.all.items) |s| {
            if (s.last <= after or s.last > upto) continue;
            for (out.items) |b| if (eql(u8, b, &s.board)) continue :next;
            try out.append(r.a, try r.a.dupe(u8, &s.board));
        }
        return out.items;
    }

    /// Notes who is on a board, for its changes after one number and up to another.
    pub fn seenBy(x: *Signs, io: Io, board: m.Id, people: []const m.Id, after: u64, upto: u64) Allocator.Error!void {
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        for (x.all.items) |s| {
            if (s.last <= after or s.last > upto or !eql(u8, board, &s.board)) continue;
            const all = try x.gpa.alloc([36]u8, people.len);
            for (people, all) |p, *o| o.* = p[0..36].*;
            x.gpa.free(s.people);
            s.people = all;
        }
    }

    /// The boards that somebody is on, and the number of the last change before that was read. Signs come
    /// at once, but the event that takes them off a board may still be on its way. So for later changes
    /// it matters who was on the board then.
    pub const Boards = struct { on: []const [36]u8 = &.{}, upto: u64 = 0 };

    /// What somebody was told of signs, and which ones they get to see.
    pub const Reader = struct {
        /// The number of the last change they know of.
        after: u64 = 0,
        /// Who it is. They don't hear of themselves.
        who: m.Id,
        /// The person that is, or whose agent it is.
        person: m.Id,
        boards: Boards,
        /// The only one they follow, or empty.
        board: m.Id,

        fn sees(d: Reader, b: Boards, s: *const Sign) bool {
            if (d.board.len > 0 and !eql(u8, d.board, &s.board) or eql(u8, d.who, &s.who)) return false;
            return has(b.on, &s.board) and (s.last <= b.upto or has(s.people, d.person));
        }

        fn has(all: []const [36]u8, id: []const u8) bool {
            for (all) |*x| if (eql(u8, x, id)) return true;
            return false;
        }
    };

    /// Writes what changed after the last time, up to a number.
    pub fn news(x: *Signs, io: Io, d: Reader, upto: u64, out: *std.ArrayList(u8)) error{ OutOfMemory, TooFarBehind }!void {
        if (d.after >= upto) return;
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        // Whoever knows of none has missed no end.
        if (d.after > 0 and d.after < x.forgotten) return error.TooFarBehind;
        var i = x.all.items.len;
        while (i > 0 and x.all.items[i - 1].last > d.after) i -= 1;
        for (x.all.items[i..]) |s| {
            if (s.last > upto) break;
            if (s.ended and s.first > d.after or !d.sees(d.boards, s)) continue;
            try s.print(x.gpa, out, s.ended);
        }
    }

    /// Writes what is different for somebody who is on other boards than before.
    pub fn moved(x: *Signs, io: Io, d: Reader, before: Boards, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (d.after == 0) return;
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        for (x.all.items) |s| {
            // They hear of what comes after that anyway.
            if (s.last > d.after) break;
            const did, const does = .{ d.sees(before, s), d.sees(d.boards, s) };
            if (did != does and !s.ended) try s.print(x.gpa, out, did);
        }
    }
};

test "signs" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r: rules.Request = .{ .io = t.io, .a = a };
    var hub: live.Hub = try .init(t.allocator);
    var x: Signs = .{ .gpa = a, .hub = &hub };
    const id = struct {
        fn of(comptime n: u8) m.Id {
            return "0190a000-0000-7000-8000-0000000000" ++ [_]u8{ '0' + n / 10, '0' + n % 10 };
        }
    }.of;
    var card = std.mem.zeroInit(m.Card, .{ .id = id(1), .boardId = id(2) });
    const boards_on = [_][36]u8{id(2)[0..36].*};
    const on: Signs.Boards = .{ .on = &boards_on, .upto = 1000 };
    var sam: Signs.Reader = .{ .who = id(3), .person = id(3), .boards = on, .board = "" };
    const linda: m.ActorRef = .{ .name = "Linda", .automated = false, .personId = id(4) };
    const hears = struct {
        fn hears(s: *Signs, d: *Signs.Reader, words: []const []const u8) !void {
            var out: std.ArrayList(u8) = .empty;
            const upto = s.count.load(.acquire);
            try s.news(t.io, d.*, upto, &out);
            d.after = upto;
            try t.expectEqual(words.len, std.mem.count(u8, out.items, "event: working"));
            for (words) |w| try t.expect(std.mem.find(u8, out.items, w) != null);
        }
    }.hears;
    try x.show(&r, card, linda, .comment, 15);
    try hears(&x, &sam, &.{"\"on\":\"comment\""});
    try x.show(&r, card, linda, .comment, 15);
    try hears(&x, &sam, &.{});
    x.stop(t.io, id(1), id(4), null);
    try hears(&x, &sam, &.{"\"}}"});
    // An end is nothing to whoever never heard of the sign.
    var late: Signs.Reader = .{ .who = id(3), .person = id(3), .boards = on, .board = "" };
    try hears(&x, &late, &.{});
    // Two at once, and one that goes away by itself.
    try x.show(&r, card, linda, .thinking, 0);
    card.id = id(5);
    try x.show(&r, card, linda, .thinking, 100);
    try hears(&x, &sam, &.{ id(1), id(5) });
    x.tidy(t.io);
    try hears(&x, &sam, &.{id(1)});
    // Somebody who is taken off the board, and put on it again.
    var out: std.ArrayList(u8) = .empty;
    sam.boards = .{};
    try x.moved(t.io, sam, on, &out);
    try t.expectEqual(1, std.mem.count(u8, out.items, "\"}}"));
    sam.boards = on;
    try x.moved(t.io, sam, .{}, &out);
    try t.expectEqual(1, std.mem.count(u8, out.items, "thinking"));
    // What Linda was thinking about, but not what she did before.
    x.heard(t.io, .{ .type = "card.updated", .at = .{ .us = 0 }, .who = id(4), .card = id(5), .board = id(2) });
    try hears(&x, &sam, &.{});
    x.heard(t.io, .{ .type = "card.updated", .at = r.now(), .who = id(4), .card = id(5), .board = id(2) });
    try hears(&x, &sam, &.{id(5)});
    // It isn't known yet that Sam was taken off the board, and then Sam is on it.
    sam.boards.upto = 0;
    try x.show(&r, card, linda, .comment, 15);
    try hears(&x, &sam, &.{});
    x.stop(t.io, id(5), id(4), null);
    try hears(&x, &sam, &.{});
    try x.show(&r, card, linda, .comment, 15);
    const from, const upto = .{ sam.after, x.count.load(.acquire) };
    try t.expectEqual(1, (try x.changed(&r, from, upto)).len);
    try t.expectEqual(0, (try x.changed(&r, upto, upto)).len);
    try x.seenBy(t.io, id(2), &.{ id(4), id(3) }, from, upto);
    try hears(&x, &sam, &.{id(5)});
    x.stop(t.io, id(5), id(4), null);
    // Somebody who works on a card shows that next to what they do there, and it stays when that is done.
    sam.boards.upto = 1000;
    try hears(&x, &sam, &.{id(5)});
    try x.show(&r, card, linda, .card, 1);
    try x.show(&r, card, linda, .thinking, 15);
    try hears(&x, &sam, &.{ "\"on\":\"card\"}", "thinking" });
    const ring = x.by_key.get(keyOf(id(5), id(4), .card)).?;
    try t.expect(ring.until > Signs.now(t.io) + 200_000);
    ring.until = 0;
    x.heard(t.io, .{ .type = "comment.created", .at = r.now(), .who = id(4), .card = id(5), .board = id(2) });
    try t.expect(ring.until > Signs.now(t.io) + 200_000);
    try hears(&x, &sam, &.{"\"}}"});
    ring.until = 0;
    for ([_]Happened{
        .{ .type = "comment.created", .at = r.now(), .who = id(3), .card = id(5), .board = id(2) },
        .{ .type = "card.assigned", .at = r.now(), .who = id(3), .card = id(5), .board = id(2), .to = id(4) },
        .{ .type = "card.moved", .at = r.now(), .who = id(3), .card = id(5), .board = id(2) },
    }) |h| x.heard(t.io, h);
    try t.expectEqual(0, ring.until);
    try hears(&x, &sam, &.{});
    x.stop(t.io, id(5), id(4), .thinking);
    try t.expect(!ring.ended);
    for ([_]Happened{
        .{ .type = "card.assigned", .at = r.now(), .who = id(3), .card = id(5), .board = id(2), .to = id(3) },
        .{ .type = "card.moved", .at = r.now(), .who = id(4), .card = id(5), .board = id(6) },
    }) |h| {
        x.heard(t.io, h);
        try hears(&x, &sam, &.{"\"on\":\"card\",\"ended\":true}"});
        try x.show(&r, card, linda, .card, 15);
        try hears(&x, &sam, &.{"\"on\":\"card\"}"});
    }
    x.stop(t.io, id(5), id(4), null);
    try hears(&x, &sam, &.{"ended"});
    // The ends are forgotten, and whoever missed them starts again.
    for (x.all.items) |s| s.until = 0;
    x.due.store(0, .release);
    x.tidy(t.io);
    try t.expectEqual(0, x.all.items.len);
    sam.after = 1;
    try t.expectError(error.TooFarBehind, hears(&x, &sam, &.{}));
}
