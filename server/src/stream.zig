//! The live streams. One thread passes events on to everyone who follows, so somebody who only has a
//! page open costs a few kilobytes, and no thread. What needs the database, such as catching up or
//! checking that somebody still may, is done by a few others, which give the stream back after that.
const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const eql = std.mem.eql;
const main = @import("main.zig");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const live = @import("live.zig");
const Signs = @import("signs.zig").Signs;
const boards = @import("boards.zig");
const network = @import("address").network;
const App = main.App;
const Connection = @import("lobby.zig").Connection;
const lanes = @import("lanes.zig");
const Request = rules.Request;

/// What is read for one that is behind, in bytes. The last event may go over it.
const most_at_once = 256 << 10;
/// What may wait for everybody who follows. Whoever is slow then has to come back, and goes on from there.
const most_waiting = 64 << 20;

pub const Stream = struct {
    app: *App,
    /// Holds all of it.
    keep: std.heap.ArenaAllocator.State,
    headers: main.Headers,
    peer: network.Address,
    visitor: main.Visitor,
    team: *Team,
    person: m.Id,
    /// The agent or script, or the person.
    who: m.Id,
    automated: bool,
    /// The only one that is followed, or empty.
    board: m.Id,
    /// The last event that it had. While the thread for everybody has it, and it isn't behind, that is at
    /// least the last one of its team that was passed on: those that aren't for it aren't counted here.
    after: i64,
    /// The boards that the person is on. Somebody can be put on one or taken off it at any time. An
    /// event says so, and is always before the ones that depend on it.
    on: Signs.Boards = .{},

    socket: Io.net.Stream = undefined,
    /// What the connection didn't take yet.
    waiting: std.ArrayList(u8) = .empty,
    /// When access was checked, and when something was said, in ms.
    checked: i64 = 0,
    said: i64 = 0,
    /// Whether there may be events in the database that it hasn't had.
    behind: bool = true,
    /// Whether access may have ended.
    doubted: bool = false,
    /// Whether nothing comes after what is waiting.
    over: bool = false,
    /// How often access may have ended when somebody last took care of it.
    checks: u64,
    place: usize = 0,
    /// Its place among those that somebody has.
    share: *lanes.Share,
    /// The last change that was told of who is busy on a card, and whether there may be more to tell. If
    /// not, it is as far as everybody.
    signs: u64 = 0,
    unsigned: bool = true,
    /// The memory for what is waiting, as it was counted.
    counted: usize = 0,
    next: ?*Stream = null,

    pub fn leave(s: *Stream) void {
        s.app.boards.hub.leave(s.app.io);
        s.share.give(.streams, 1);
        s.share.leave();
        const gpa = s.app.gpa;
        gpa.free(s.on.on);
        s.waiting.deinit(gpa);
        _ = s.team.users.fetchSub(1, .release);
        _ = s.app.streams.waiting.fetchSub(s.counted, .monotonic);
        s.keep.promote(gpa).deinit();
    }

    /// Counts the memory for what is waiting, and says whether there is enough for everybody.
    fn count(s: *Stream) bool {
        const size, const all = .{ s.waiting.capacity, &s.app.streams.waiting };
        defer s.counted = size;
        if (size <= s.counted) {
            _ = all.fetchSub(s.counted - size, .monotonic);
            return true;
        }
        const more = size - s.counted;
        return all.fetchAdd(more, .monotonic) + more <= most_waiting;
    }

    /// The beginning of the answer, still by the thread of the connection.
    pub fn greet(s: *Stream, http: *std.http.Server.Request, safe: []const std.http.Header, from: *Connection) !void {
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        const seq = seq: {
            const c = try s.app.boards.db.read(&r);
            defer s.app.boards.db.done(&r, c);
            break :seq try store.lastSeq(c, &r, &s.team.owner);
        };
        s.app.gpa.free((try s.look()).on);
        const headers = try std.mem.concat(r.a, std.http.Header, &.{ safe, &.{
            .{ .name = "content-type", .value = "text/event-stream" },
            .{ .name = "cache-control", .value = "no-store" },
            .{ .name = "x-accel-buffering", .value = "no" },
        } });
        // From here on this file writes the pieces itself.
        _ = try http.respondStreaming(&.{}, .{ .respond_options = .{ .extra_headers = headers } });
        try s.say("event: ping\ndata: {{\"seq\":{d},\"version\":\"" ++ main.version ++ "\"}}\n\n", .{seq});
        try http.server.out.writeAll(s.waiting.items);
        try http.server.out.flush();
        // What the connection didn't take yet.
        s.waiting.clearAndFree(s.app.gpa);
        try s.waiting.appendSlice(s.app.gpa, from.rest.items[from.sent..]);
        s.checked = now(s.app.io);
        s.said = s.checked;
    }

    /// Reads which boards somebody is on, and returns the ones from before. The caller frees them.
    fn look(s: *Stream) !Signs.Boards {
        const upto = s.app.boards.signs.count.load(.acquire);
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        const c = try s.app.boards.db.read(&r);
        defer s.app.boards.db.done(&r, c);
        const all = try store.boardsOf(c, &r, s.person);
        const on = try s.app.gpa.alloc([36]u8, all.len);
        for (all, on) |b, *o| o.* = b.board[0..36].*;
        defer s.on = .{ .on = on, .upto = upto };
        return s.on;
    }

    fn reader(s: *const Stream) Signs.Reader {
        return .{ .after = s.signs, .who = s.who, .person = s.person, .boards = s.on, .board = s.board };
    }

    /// The boards that it hears of.
    fn follows(s: *const Stream) []const [36]u8 {
        if (s.board.len == 0) return s.on.on;
        for (s.on.on, 0..) |*b, i| if (eql(u8, b, s.board)) return s.on.on[i..][0..1];
        return &.{};
    }

    /// Says who is busy on the boards that are new, and no longer on the ones that are gone.
    fn compare(s: *Stream, before: Signs.Boards) !void {
        defer s.app.gpa.free(before.on);
        try s.app.boards.signs.moved(s.app.io, s.reader(), before, &s.waiting);
    }

    fn sees(s: *const Stream, board: []const u8) bool {
        for (s.on.on) |*b| if (eql(u8, b, board)) return true;
        return false;
    }

    fn wants(s: *const Stream, e: live.About) bool {
        if (e.to.len > 0) {
            if (!boards.among(e.to, s.person)) return false;
        } else if (e.board.len > 0) {
            if (!s.sees(e.board)) return false;
        }
        // Agents only follow boards, and only the devices of a person need to know what was seen.
        if (s.automated and (e.board.len == 0 or e.seen)) return false;
        return s.board.len == 0 or eql(u8, s.board, e.board);
    }

    fn say(s: *Stream, comptime format: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(s.app.gpa, format, args);
        defer s.app.gpa.free(text);
        try s.waiting.print(s.app.gpa, "{x}\r\n{s}\r\n", .{ text.len, text });
    }

    /// Does what needs the database. Afterwards the stream can go on.
    fn mend(s: *Stream) !void {
        const io = s.app.io;
        if (s.doubted or now(io) - s.checked >= s.app.heartbeat.toMilliseconds()) {
            s.doubted = false;
            if (!try s.welcome()) {
                s.over = true;
                return;
            }
            s.checked = now(io);
        }
        if (s.behind) try s.catchUp();
        if (!s.over and s.waiting.items.len == 0 and now(io) - s.said >= s.app.heartbeat.toMilliseconds()) try s.say("event: ping\ndata: {{}}\n\n", .{});
    }

    /// Whether whoever follows still may.
    fn welcome(s: *Stream) !bool {
        if (s.app.stopping.load(.acquire)) return false;
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        return s.visitor.holds(try s.app.identify(&r, s.headers, s.headers.visit(s.peer)));
    }

    /// Takes the next events from the database.
    fn catchUp(s: *Stream) !void {
        var arena = s.app.takeArena();
        defer s.app.giveArena(arena);
        var r: Request = .{ .io = s.app.io, .a = arena.allocator() };
        const rows, const last = read: {
            const c = try s.app.boards.db.read(&r);
            defer s.app.boards.db.done(&r, c);
            break :read .{ try store.eventsSince(c, &r, &s.team.owner, s.after, 50, most_at_once), try store.lastSeq(c, &r, &s.team.owner) };
        };
        if (if (rows.len > 0) rows[0].seq != s.after + 1 else last != s.after) {
            s.after = last;
            try s.say("event: reset\ndata: {{\"seq\":{d}}}\n\n", .{last});
            // What isn't kept any more may have been about who follows, or about who is on a board.
            try s.compare(try s.look());
            s.over = !try s.welcome() or s.board.len > 0 and !s.sees(s.board);
            return;
        }
        for (rows) |row| {
            const about = try read(&r, &s.team.owner, row);
            s.after = about.seq;
            const before = if (boards.among(about.moved, s.person)) try s.look() else null;
            defer if (before) |x| s.compare(x) catch {
                s.over = true;
            };
            if (!s.wants(about)) continue;
            try s.say("event: change\nid: {d}\ndata: {s}\n\n", .{ about.seq, try toSend(&r, about, row) });
            if (s.ends(about)) {
                s.over = true;
                return;
            }
        }
        s.behind = s.after < last;
    }

    /// Whether it is the last thing that somebody who follows one board hears.
    fn ends(s: *const Stream, e: live.About) bool {
        return e.removed and s.board.len > 0;
    }
};

/// Those who share boards: everybody who uses the install, or one team when it has several. Each has its own
/// events, with their own numbers.
pub const Team = struct {
    owner: [36]u8,
    /// How many streams it has, also those with somebody who mends.
    users: std.atomic.Value(u32) = .init(1),
    /// The last event that was passed on, or 0 before the first one.
    last: i64 = 0,
    /// Whether events after it have to be read from the database first, because another server
    /// saved them. Until then nothing else is passed on.
    hole: bool = false,
    /// The last event that was heard of in the meantime.
    heard: i64 = 0,
    filling: Filling = .{},
    next: ?*Team = null,

    const Filling = struct {
        /// Everybody has to read the database, up to at least this event.
        start: ?i64 = null,
        said: []const *live.Said = &.{},
        /// Whether there are more after these.
        more: bool = false,
    };
};

/// What a saved event is about.
fn read(r: *Request, owner: m.Id, row: anytype) !live.About {
    const Head = struct {
        seq: i64 = 0,
        type: []const u8 = "",
        actor: struct { personId: ?[]const u8 = null } = .{},
        boardId: ?[]const u8 = null,
        to: ?[]const []const u8 = null,
        seen: ?m.Seen = null,
        changes: []const struct { kind: []const u8 = "", id: []const u8 = "" } = &.{},
    };
    var e = std.json.parseFromSliceLeaky(Head, r.a, row.payload, .{ .ignore_unknown_fields = true }) catch return r.internal("event {d} can't be read", .{row.seq});
    e.seq = row.seq;
    return .of(r.a, owner, e);
}

fn toSend(r: *Request, about: live.About, row: anytype) ![]const u8 {
    return if (about.to.len == 0) row.payload else m.eventToSend(r.a, row.payload);
}

fn now(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

/// Whether whoever followed has left. What they say doesn't matter.
pub fn gone(s: Io.net.Stream) bool {
    var room: [512]u8 = undefined;
    const n = linux.recvfrom(s.socket.handle, &room, room.len, linux.MSG.DONTWAIT, null, null);
    return switch (linux.errno(n)) {
        .SUCCESS => n == 0,
        .AGAIN, .INTR => false,
        else => true,
    };
}

/// Sends as much as the connection takes at once.
pub fn put(s: Io.net.Stream, bytes: []const u8) !usize {
    const n = linux.sendto(s.socket.handle, bytes.ptr, bytes.len, linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL, null, 0);
    return switch (linux.errno(n)) {
        .SUCCESS => n,
        .AGAIN, .INTR => 0,
        else => error.Gone,
    };
}

/// Streams or teams that wait for something.
fn Line(comptime T: type) type {
    return struct {
        const Self = @This();

        first: ?*T = null,
        last: ?*T = null,
        lock: Io.Mutex = .init,

        fn add(l: *Self, io: Io, s: *T) void {
            l.lock.lockUncancelable(io);
            defer l.lock.unlock(io);
            s.next = null;
            if (l.last) |x| x.next = s else l.first = s;
            l.last = s;
        }

        fn take(l: *Self, io: Io) ?*T {
            l.lock.lockUncancelable(io);
            defer l.lock.unlock(io);
            const s = l.first orelse return null;
            l.first = s.next;
            if (l.first == null) l.last = null;
            return s;
        }
    };
}

pub const Streams = struct {
    const menders = 3;
    /// Somebody whose connection takes less than comes in reads the rest from the database, once
    /// this many bytes are through.
    const patience = 64 << 10;

    app: *App,
    poll: i32,
    /// The streams that this thread takes care of. The others are with those who mend.
    all: std.ArrayList(*Stream) = .empty,
    /// The same ones by who follows, and by the boards they hear of. An event only goes through those it
    /// may be for: going through everybody each time is a lot of work when many people are online.
    by_person: Index = .empty,
    by_board: Index = .empty,
    by_owner: Index = .empty,
    /// The ones an event goes through right now. It always has room for everybody.
    now_for: std.ArrayList(*Stream) = .empty,
    /// The last events that were passed on, for those who were with somebody who mends.
    recent: [256]?*live.Said = @splat(null),
    /// How many were passed on.
    passed: usize = 0,
    news: live.Follower,
    /// Those with streams, by their owner. Only the thread for everybody takes them out.
    teams: std.array_hash_map.Auto([36]u8, *Team) = .empty,
    teams_lock: Io.Mutex = .init,
    /// Those whose next events have to be read from the database, and those where that is done.
    holes: Line(Team) = .{},
    filled: Line(Team) = .{},
    /// The last change to a sign that was passed on.
    signs: u64 = 0,
    /// The last one to look up who is on the board for, and whether that is under way.
    upto: u64 = 0,
    looking: bool = false,
    asked: std.atomic.Value(bool) = .init(false),
    /// The last one for which it was looked up.
    looked: std.atomic.Value(u64) = .init(0),
    /// The boards with changes to signs up to there.
    signed: []const [36]u8 = &.{},
    /// The memory for what waits for everybody.
    waiting: std.atomic.Value(usize) = .init(0),
    broken: Line(Stream) = .{},
    work: Io.Semaphore = .{},
    mended: Line(Stream) = .{},

    const Index = std.AutoHashMapUnmanaged([36]u8, std.ArrayList(*Stream));

    pub fn start(app: *App, group: *Io.Group) !*Streams {
        const t = try app.gpa.create(Streams);
        const poll = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        if (linux.errno(poll) != .SUCCESS) return error.SystemResources;
        t.* = .{ .app = app, .poll = @intCast(poll), .news = app.boards.hub.listen(app.io) };
        try t.control(linux.EPOLL.CTL_ADD, app.boards.hub.bell, linux.EPOLL.IN, null);
        try group.concurrent(app.io, run, .{t});
        for (0..menders) |_| try group.concurrent(app.io, mendAll, .{t});
        return t;
    }

    /// The team of a stream that begins. From here on it notes how far it is.
    pub fn join(t: *Streams, owner: m.Id) !*Team {
        t.teams_lock.lockUncancelable(t.app.io);
        defer t.teams_lock.unlock(t.app.io);
        if (t.teams.get(owner[0..36].*)) |team| {
            _ = team.users.fetchAdd(1, .monotonic);
            return team;
        }
        const team = try t.app.gpa.create(Team);
        errdefer t.app.gpa.destroy(team);
        team.* = .{ .owner = owner[0..36].* };
        try t.teams.put(t.app.gpa, team.owner, team);
        return team;
    }

    fn teamOf(t: *Streams, owner: m.Id) ?*Team {
        t.teams_lock.lockUncancelable(t.app.io);
        defer t.teams_lock.unlock(t.app.io);
        return t.teams.get(owner[0..36].*);
    }

    /// Something may be new for every team. Those that nobody follows any more are forgotten first.
    fn missingAll(t: *Streams) void {
        t.teams_lock.lockUncancelable(t.app.io);
        defer t.teams_lock.unlock(t.app.io);
        t.forgetTeams();
        for (t.teams.values()) |team| t.missing(team, std.math.maxInt(i64));
    }

    /// The caller holds the lock.
    fn forgetTeams(t: *Streams) void {
        var i = t.teams.count();
        while (i > 0) {
            i -= 1;
            const team = t.teams.values()[i];
            if (team.hole or team.users.load(.acquire) > 0) continue;
            t.teams.swapRemoveAt(i);
            t.app.gpa.destroy(team);
        }
    }

    /// Takes over a stream, with its connection.
    pub fn adopt(t: *Streams, s: *Stream) void {
        // Somebody who takes nothing for a minute has left.
        std.posix.setsockopt(s.socket.socket.handle, std.posix.IPPROTO.TCP, std.os.linux.TCP.USER_TIMEOUT, std.mem.asBytes(&@as(c_int, 60_000))) catch {};
        t.broken.add(t.app.io, s);
        t.work.post(t.app.io);
    }

    fn mendAll(t: *Streams) void {
        const io = t.app.io;
        while (true) {
            t.work.waitUncancelable(io);
            if (t.asked.swap(false, .acquire)) {
                t.lookUp() catch {
                    std.log.err("who is on a board can't be read", .{});
                    io.sleep(.fromSeconds(1), .awake) catch {};
                    t.ask();
                };
                continue;
            }
            if (t.holes.take(io)) |team| {
                if (t.fill(team)) {
                    t.filled.add(io, team);
                    t.app.boards.hub.ring();
                } else |_| {
                    std.log.err("new events can't be read", .{});
                    io.sleep(.fromSeconds(1), .awake) catch {};
                    t.askToFill(team);
                }
                continue;
            }
            const s = t.broken.take(io) orelse continue;
            // Many can be waiting, and those who left in the meantime need nothing any more.
            if (gone(s.socket)) {
                close(s);
                continue;
            }
            s.mend() catch {
                s.over = true;
            };
            if (!s.count()) {
                close(s);
                continue;
            }
            t.mended.add(io, s);
            t.app.boards.hub.ring();
        }
    }

    fn ask(t: *Streams) void {
        t.asked.store(true, .release);
        t.work.post(t.app.io);
    }

    fn askToFill(t: *Streams, team: *Team) void {
        t.holes.add(t.app.io, team);
        t.work.post(t.app.io);
    }

    /// Reads the events of a team that weren't passed on yet, once for everybody who follows.
    fn fill(t: *Streams, team: *Team) !void {
        const gpa = t.app.gpa;
        var arena = t.app.takeArena();
        defer t.app.giveArena(arena);
        var r: Request = .{ .io = t.app.io, .a = arena.allocator() };
        team.filling = .{};
        const rows, const last = rows: {
            const c = try t.app.boards.db.read(&r);
            defer t.app.boards.db.done(&r, c);
            const last = try store.lastSeq(c, &r, &team.owner);
            // After a long time when nobody followed there is nothing to pass on.
            const few = team.last > 0 and last - team.last <= 256;
            break :rows .{ if (few) try store.eventsSince(c, &r, &team.owner, team.last, 50, most_at_once) else &.{}, last };
        };
        if (last <= team.last) return;
        if (rows.len == 0 or rows[0].seq != team.last + 1) {
            team.filling.start = last;
            return;
        }
        const said = try gpa.alloc(*live.Said, rows.len);
        var n: usize = 0;
        errdefer {
            for (said[0..n]) |s| s.drop(gpa);
            gpa.free(said);
        }
        while (n < rows.len) : (n += 1) {
            const about = try read(&r, &team.owner, rows[n]);
            said[n] = try .make(gpa, about, try toSend(&r, about, rows[n]));
        }
        team.filling = .{ .said = said, .more = rows[rows.len - 1].seq < last };
    }

    /// Reads who is on the boards where signs changed, once for everybody who follows.
    fn lookUp(t: *Streams) !void {
        var arena = t.app.takeArena();
        defer t.app.giveArena(arena);
        var r: Request = .{ .io = t.app.io, .a = arena.allocator() };
        const signs = &t.app.boards.signs;
        const changed = try signs.changed(&r, t.signs, t.upto);
        for (changed) |board| {
            const people = people: {
                const c = try t.app.boards.db.read(&r);
                defer t.app.boards.db.done(&r, c);
                break :people try store.peopleOn(c, &r, board);
            };
            try signs.seenBy(r.io, board, people, t.signs, t.upto);
        }
        const signed = try t.app.gpa.alloc([36]u8, changed.len);
        for (changed, signed) |b, *o| o.* = b[0..36].*;
        t.app.gpa.free(t.signed);
        t.signed = signed;
        t.looked.store(t.upto, .release);
        t.app.boards.hub.ring();
    }

    fn control(t: *Streams, what: u32, fd: i32, events: u32, s: ?*Stream) !void {
        var e: linux.epoll_event = .{ .events = events, .data = .{ .ptr = @intFromPtr(s) } };
        if (linux.errno(linux.epoll_ctl(t.poll, what, fd, &e)) != .SUCCESS) return error.SystemResources;
    }

    fn run(t: *Streams) void {
        const io = t.app.io;
        var due = now(io);
        while (true) {
            var events: [64]linux.epoll_event = undefined;
            const signs = &t.app.boards.signs;
            const never = std.math.maxInt(i64);
            const next_due = @min(if (t.all.items.len == 0) never else due, signs.due.load(.acquire));
            const wait: i32 = if (next_due == never) -1 else @intCast(std.math.clamp(next_due - now(io), 0, std.time.ms_per_min));
            const n = linux.epoll_wait(t.poll, &events, events.len, wait);
            if (linux.errno(n) != .SUCCESS) continue;
            const heartbeat = t.app.heartbeat.toMilliseconds();
            for (events[0..n]) |e| {
                const s: *Stream = @ptrFromInt(if (e.data.ptr == 0) {
                    t.app.boards.hub.silence();
                    continue;
                } else e.data.ptr);
                if (e.events & (linux.EPOLL.IN | linux.EPOLL.RDHUP | linux.EPOLL.HUP | linux.EPOLL.ERR) != 0 and gone(s.socket)) {
                    t.end(s);
                } else if (e.events & linux.EPOLL.OUT != 0) t.push(s);
            }
            signs.tidy(io);
            // The events that ended these are already there, and are told first.
            const upto = t.looked.load(.acquire);
            while (t.filled.take(io)) |team| t.takeFilling(team);
            while (t.news.hear(io)) |heard| t.hear(heard);
            if (upto > t.signs) {
                const before = t.signs;
                t.signs = upto;
                for (t.signed) |*b| for (t.among(&t.by_board, b)) |s| {
                    if (!s.unsigned) s.signs = @max(s.signs, before);
                    s.unsigned = true;
                    t.tellSigns(s);
                };
                t.looking = false;
            }
            if (!t.looking and signs.count.load(.acquire) > t.signs) {
                t.upto, t.looking = .{ signs.count.load(.acquire), true };
                t.ask();
            }
            while (t.mended.take(io)) |s| {
                due = @min(due, s.checked + heartbeat, s.said + heartbeat);
                // It may be gone after this.
                t.welcomeBack(s);
            }
            const time = now(io);
            if (time < due) continue;
            due = time + heartbeat;
            var i = t.all.items.len;
            while (i > 0) {
                i -= 1;
                const s = t.all.items[i];
                const next = @min(s.checked, s.said) + heartbeat;
                if (next > time) {
                    due = @min(due, next);
                } else if (s.waiting.items.len == 0) {
                    t.mend(s);
                } else if (s.said + heartbeat > time) {
                    due = @min(due, s.said + heartbeat);
                } else t.end(s); // they take nothing any more
            }
            // Not for each of them at its own moment, because this goes through everybody.
            due = @max(due, time + @divTrunc(heartbeat, 64));
            t.teams_lock.lockUncancelable(io);
            defer t.teams_lock.unlock(io);
            t.forgetTeams();
        }
    }

    fn hear(t: *Streams, heard: live.Follower.Heard) void {
        switch (heard) {
            .check => t.checkEverybody(),
            .behind => t.missingAll(),
            .said => |e| {
                defer e.drop(t.app.gpa);
                const team = t.teamOf(e.about.owner) orelse return;
                const seq = e.about.seq;
                if (seq <= team.last) return;
                // The database has this one too.
                if (team.hole or e.payload.len == 0 or team.last > 0 and seq > team.last + 1) t.missing(team, seq) else t.pass(team, e);
            },
        }
    }

    /// Notes that there is something up to an event that has to be read from the database.
    fn missing(t: *Streams, team: *Team, seq: i64) void {
        team.heard = @max(team.heard, seq);
        if (team.hole) return;
        team.hole = true;
        t.fillNext(team);
    }

    fn fillNext(t: *Streams, team: *Team) void {
        team.heard = 0;
        t.askToFill(team);
    }

    fn takeFilling(t: *Streams, team: *Team) void {
        const f = team.filling;
        if (f.start) |last| {
            for (t.among(&t.by_owner, &team.owner)) |s| t.lag(s);
            team.last = last;
        }
        for (f.said) |e| {
            t.pass(team, e);
            e.drop(t.app.gpa);
        }
        t.app.gpa.free(f.said);
        // More may have been saved after that was read.
        if (f.more or team.heard > team.last) return t.fillNext(team);
        team.hole = false;
        for (t.among(&t.by_owner, &team.owner)) |s| t.tellSigns(s);
    }

    /// Those with a person, board, or owner, to go through while some of them leave.
    fn among(t: *Streams, index: *const Index, id: []const u8) []const *Stream {
        if (id.len != 36) return &.{};
        const found = index.get(id[0..36].*) orelse return &.{};
        t.now_for.clearRetainingCapacity();
        t.now_for.appendSliceAssumeCapacity(found.items);
        return t.now_for.items;
    }

    /// Passes the next event of a team on. Whoever was behind it before still is.
    fn pass(t: *Streams, team: *Team, e: *live.Said) void {
        const about = e.about;
        if (about.seq <= team.last) return;
        defer team.last = about.seq;
        const slot = &t.recent[t.passed % t.recent.len];
        t.passed += 1;
        if (slot.*) |old| old.drop(t.app.gpa);
        slot.* = e;
        _ = e.users.fetchAdd(1, .monotonic);
        var frame: std.ArrayList(u8) = .empty;
        defer frame.deinit(t.app.gpa);
        // What changes who sees which board is read from the database.
        for (about.moved) |person| for (t.among(&t.by_person, person)) |s| {
            if (about.seq > s.after) t.lag(s);
        };
        if (team.last > 0 and about.to.len > 0) {
            for (about.to) |person| for (t.among(&t.by_person, person)) |s| t.give(s, e, &frame);
        } else if (team.last > 0 and about.board.len > 0) {
            for (t.among(&t.by_board, about.board)) |s| t.give(s, e, &frame);
        } else {
            // Before the first one, nobody knows how far the others are.
            for (t.among(&t.by_owner, &team.owner)) |s| t.give(s, e, &frame);
        }
    }

    /// Gives somebody an event, if it is for them. The stream may be gone after this.
    fn give(t: *Streams, s: *Stream, e: *const live.Said, frame: *std.ArrayList(u8)) void {
        const gpa, const about = .{ t.app.gpa, e.about };
        if (s.behind or about.seq <= s.after) return;
        if (about.seq != @max(s.after, s.team.last) + 1 or s.waiting.items.len > patience) return t.lag(s);
        if (!s.wants(about)) return;
        if (frame.items.len == 0) {
            write(gpa, frame, e) catch {
                frame.clearRetainingCapacity();
                return t.lag(s);
            };
        }
        s.after = about.seq;
        t.send(s, frame.items);
    }

    fn write(gpa: std.mem.Allocator, out: *std.ArrayList(u8), e: *const live.Said) !void {
        const head = "event: change\nid: {d}\ndata: ";
        const size = std.fmt.count(head, .{e.about.seq}) + e.payload.len + 2;
        try out.ensureUnusedCapacity(gpa, size + 32);
        try out.print(gpa, "{x}\r\n" ++ head ++ "{s}\n\n\r\n", .{ size, e.about.seq, e.payload });
    }

    /// Adds what was passed on in the meantime to what is waiting for somebody. False when they have to
    /// read the database again. Without this, somebody who does could be behind once more each time.
    fn replay(t: *Streams, s: *Stream) bool {
        for (t.passed -| t.recent.len..t.passed) |i| {
            const e = t.recent[i % t.recent.len].?;
            if (e.about.seq != s.after + 1 or !eql(u8, e.about.owner, &s.team.owner)) continue;
            if (boards.among(e.about.moved, s.person) or s.waiting.items.len > patience) return false;
            if (s.wants(e.about)) write(t.app.gpa, &s.waiting, e) catch return false;
            s.after = e.about.seq;
        }
        return s.after >= s.team.last;
    }

    /// Lets somebody read what comes next from the database, once they took what is waiting.
    fn lag(t: *Streams, s: *Stream) void {
        if (!s.behind) s.after = @max(s.after, s.team.last);
        s.behind = true;
        if (s.waiting.items.len == 0) t.mend(s);
    }

    fn checkEverybody(t: *Streams) void {
        var i = t.all.items.len;
        while (i > 0) {
            i -= 1;
            const s = t.all.items[i];
            // Nothing more may be said to somebody whose access may have ended.
            s.doubted = true;
            t.mend(s);
        }
    }

    /// Hands a stream to those who can use the database.
    fn mend(t: *Streams, s: *Stream) void {
        t.forget(s);
        // From here on it is told nothing, so it has to know how far it is.
        if (!s.behind) s.after = @max(s.after, s.team.last);
        if (!s.unsigned) s.signs = @max(s.signs, t.signs);
        s.unsigned = true;
        s.checks = t.news.checks;
        t.adopt(s);
    }

    fn forget(t: *Streams, s: *Stream) void {
        t.control(linux.EPOLL.CTL_DEL, s.socket.socket.handle, 0, null) catch {};
        _ = t.all.swapRemove(s.place);
        if (s.place < t.all.items.len) t.all.items[s.place].place = s.place;
        t.unlist(&t.by_owner, &s.team.owner, s);
        t.unlist(&t.by_person, s.person, s);
        for (s.follows()) |*b| t.unlist(&t.by_board, b, s);
    }

    fn list(t: *Streams, index: *Index, id: []const u8, s: *Stream) !void {
        const found = try index.getOrPut(t.app.gpa, id[0..36].*);
        if (!found.found_existing) found.value_ptr.* = .empty;
        try found.value_ptr.append(t.app.gpa, s);
    }

    fn unlist(t: *Streams, index: *Index, id: []const u8, s: *Stream) void {
        const found = index.getEntry(id[0..36].*) orelse return;
        const all = found.value_ptr;
        // They mostly leave in the opposite order.
        if (std.mem.findScalarLast(*Stream, all.items, s)) |i| _ = all.swapRemove(i);
        if (all.items.len > 0) return;
        all.deinit(t.app.gpa);
        index.removeByPtr(found.key_ptr);
    }

    fn listAll(t: *Streams, s: *Stream) !void {
        try t.now_for.ensureTotalCapacity(t.app.gpa, t.all.items.len);
        try t.list(&t.by_owner, &s.team.owner, s);
        try t.list(&t.by_person, s.person, s);
        for (s.follows()) |*b| try t.list(&t.by_board, b, s);
    }

    fn welcomeBack(t: *Streams, s: *Stream) void {
        s.place = t.all.items.len;
        t.all.append(t.app.gpa, s) catch return close(s);
        t.control(linux.EPOLL.CTL_ADD, s.socket.socket.handle, linux.EPOLL.IN | linux.EPOLL.RDHUP, s) catch {
            _ = t.all.pop();
            return close(s);
        };
        t.listAll(s) catch return t.end(s);
        // Something may have happened in the meantime.
        if (s.checks < t.news.checks) s.doubted = true;
        if (s.after < s.team.last and !s.behind) {
            if (s.over or s.doubted or !t.replay(s)) s.behind = true;
            if (!s.count()) return t.end(s);
        }
        if (s.over) s.waiting.appendSlice(t.app.gpa, "0\r\n\r\n") catch return t.end(s);
        if (s.doubted and !s.over) return t.mend(s);
        if (s.waiting.items.len > 0) {
            s.said = now(t.app.io);
            return t.push(s);
        }
        if (s.behind) t.mend(s) else t.tellSigns(s);
    }

    /// Says what changed about who is busy, once everything else is said. It may be gone after this.
    fn tellSigns(t: *Streams, s: *Stream) void {
        // What ended a sign is told first.
        if (!s.unsigned or s.team.hole or s.over or s.behind or s.waiting.items.len > 0) return;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(t.app.gpa);
        t.app.boards.signs.news(t.app.io, s.reader(), t.signs, &out) catch return t.end(s);
        s.signs = @max(s.signs, t.signs);
        s.unsigned = false;
        if (out.items.len > 0) t.send(s, out.items);
    }

    fn send(t: *Streams, s: *Stream, bytes: []const u8) void {
        if (s.waiting.items.len > 0) {
            s.waiting.appendSlice(t.app.gpa, bytes) catch return t.end(s);
            return if (!s.count()) t.end(s);
        }
        const sent = put(s.socket, bytes) catch return t.end(s);
        s.said = now(t.app.io);
        if (sent == bytes.len) return;
        s.waiting.appendSlice(t.app.gpa, bytes[sent..]) catch return t.end(s);
        if (!s.count()) return t.end(s);
        t.control(linux.EPOLL.CTL_MOD, s.socket.socket.handle, linux.EPOLL.IN | linux.EPOLL.RDHUP | linux.EPOLL.OUT, s) catch t.end(s);
    }

    /// Sends what was waiting, as far as the connection takes it.
    fn push(t: *Streams, s: *Stream) void {
        const sent = put(s.socket, s.waiting.items) catch return t.end(s);
        if (sent > 0) s.said = now(t.app.io);
        s.waiting.replaceRangeAssumeCapacity(0, sent, &.{});
        const left = s.waiting.items.len > 0;
        t.control(linux.EPOLL.CTL_MOD, s.socket.socket.handle, linux.EPOLL.IN | linux.EPOLL.RDHUP | if (left) @as(u32, linux.EPOLL.OUT) else 0, s) catch return t.end(s);
        if (left) return;
        s.waiting.clearAndFree(t.app.gpa);
        _ = s.count();
        if (s.over) {
            // The connection can be used for something else.
            const socket = s.socket;
            t.forget(s);
            s.leave();
            return t.app.lobby.enter(Connection.new(t.app, socket) catch return socket.close(t.app.io));
        }
        if (s.behind) t.mend(s) else t.tellSigns(s);
    }

    fn end(t: *Streams, s: *Stream) void {
        t.forget(s);
        close(s);
    }

    fn close(s: *Stream) void {
        s.socket.shutdown(s.app.io, .both) catch {};
        s.socket.close(s.app.io);
        s.leave();
    }
};
