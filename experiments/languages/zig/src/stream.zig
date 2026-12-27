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
const network = @import("network.zig");
const App = main.App;
const Connection = @import("lobby.zig").Connection;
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
    owner: m.Id,
    person: m.Id,
    /// The agent or script, or the person.
    who: m.Id,
    automated: bool,
    /// The only one that is followed, or empty.
    board: m.Id,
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
    /// How much of what everybody is told was known when somebody last took care of it.
    checks: u64,
    gaps: u64,
    place: usize = 0,
    /// What was told of who is busy on a card.
    signs: u64 = 0,
    /// The memory for what is waiting, as it was counted.
    counted: usize = 0,
    next: ?*Stream = null,

    pub fn leave(s: *Stream) void {
        s.app.boards.hub.leave(s.app.io);
        const gpa = s.app.gpa;
        gpa.free(s.on.on);
        s.waiting.deinit(gpa);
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
            break :seq try store.lastSeq(c, &r, s.owner);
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
            break :read .{ try store.eventsSince(c, &r, s.owner, s.after, 50, most_at_once), try store.lastSeq(c, &r, s.owner) };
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
            const Head = struct { seq: i64 = 0, type: []const u8 = "", boardId: ?[]const u8 = null, to: ?[]const []const u8 = null, seen: ?m.Seen = null };
            var e = std.json.parseFromSliceLeaky(Head, r.a, row.payload, .{ .ignore_unknown_fields = true }) catch return r.internal("event {d} can't be read", .{row.seq});
            e.seq = row.seq;
            const about: live.About = .of(e);
            s.after = e.seq;
            const before = if (about.boards) try s.look() else null;
            defer if (before) |x| s.compare(x) catch {
                s.over = true;
            };
            if (!s.wants(about)) continue;
            try s.say("event: change\nid: {d}\ndata: {s}\n\n", .{ e.seq, if (e.to == null) row.payload else try m.eventToSend(r.a, row.payload) });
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

fn now(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

/// Streams that wait for something.
const Line = struct {
    first: ?*Stream = null,
    last: ?*Stream = null,
    lock: Io.Mutex = .init,

    fn add(l: *Line, io: Io, s: *Stream) void {
        l.lock.lockUncancelable(io);
        defer l.lock.unlock(io);
        s.next = null;
        if (l.last) |x| x.next = s else l.first = s;
        l.last = s;
    }

    fn take(l: *Line, io: Io) ?*Stream {
        l.lock.lockUncancelable(io);
        defer l.lock.unlock(io);
        return l.pop();
    }

    fn pop(l: *Line) ?*Stream {
        const s = l.first orelse return null;
        l.first = s.next;
        if (l.first == null) l.last = null;
        return s;
    }
};

pub const Streams = struct {
    const menders = 3;
    /// Somebody whose connection takes less than comes in reads the rest from the database, once
    /// this many bytes are through.
    const patience = 64 << 10;

    app: *App,
    poll: i32,
    /// The streams that this thread takes care of. The others are with those who mend.
    all: std.ArrayList(*Stream) = .empty,
    news: live.Follower,
    /// The last event that was passed on.
    last: i64 = 0,
    /// The last change to a sign that was passed on.
    signs: u64 = 0,
    /// The last one to look up who is on the board for, and whether that is under way.
    upto: u64 = 0,
    looking: bool = false,
    asked: std.atomic.Value(bool) = .init(false),
    /// The last one for which it was looked up.
    looked: std.atomic.Value(u64) = .init(0),
    /// The memory for what waits for everybody.
    waiting: std.atomic.Value(usize) = .init(0),
    broken: Line = .{},
    work: Io.Semaphore = .{},
    mended: Line = .{},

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
            const s = t.broken.take(io) orelse continue;
            // Many can be waiting, and those who left in the meantime need nothing any more.
            if (gone(s)) {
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

    /// Reads who is on the boards where signs changed, once for everybody who follows.
    fn lookUp(t: *Streams) !void {
        var arena = t.app.takeArena();
        defer t.app.giveArena(arena);
        var r: Request = .{ .io = t.app.io, .a = arena.allocator() };
        const signs = &t.app.boards.signs;
        for (try signs.changed(&r, t.signs, t.upto)) |board| {
            const people = people: {
                const c = try t.app.boards.db.read(&r);
                defer t.app.boards.db.done(&r, c);
                break :people try store.peopleOn(c, &r, board);
            };
            try signs.seenBy(r.io, board, people, t.signs, t.upto);
        }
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
                if (e.events & (linux.EPOLL.IN | linux.EPOLL.RDHUP | linux.EPOLL.HUP | linux.EPOLL.ERR) != 0 and gone(s)) {
                    t.end(s);
                } else if (e.events & linux.EPOLL.OUT != 0) t.push(s);
            }
            signs.tidy(io);
            // The events that ended these are already there, and are told first.
            const upto = t.looked.load(.acquire);
            while (t.news.hear(io)) |heard| t.pass(heard);
            if (upto > t.signs) {
                t.signs = upto;
                t.looking = false;
                var i = t.all.items.len;
                while (i > 0) {
                    i -= 1;
                    t.tellSigns(t.all.items[i]);
                }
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
        }
    }

    /// Whether whoever followed has left. What they say doesn't matter.
    fn gone(s: *Stream) bool {
        var room: [512]u8 = undefined;
        const n = linux.recvfrom(s.socket.socket.handle, &room, room.len, linux.MSG.DONTWAIT, null, null);
        return switch (linux.errno(n)) {
            .SUCCESS => n == 0,
            .AGAIN, .INTR => false,
            else => true,
        };
    }

    fn pass(t: *Streams, heard: live.Follower.Heard) void {
        const gpa = t.app.gpa;
        switch (heard) {
            .check => t.mendEverybody(.doubted),
            .behind => t.mendEverybody(.behind),
            .said => |e| {
                defer e.drop(gpa);
                const about = e.about;
                t.last = @max(t.last, about.seq);
                var frame: std.ArrayList(u8) = .empty;
                defer frame.deinit(gpa);
                var i = t.all.items.len;
                while (i > 0) {
                    i -= 1;
                    const s = t.all.items[i];
                    if (about.seq <= s.after) continue;
                    // What changes who sees which board is read from the database.
                    if (s.behind or about.seq != s.after + 1 or about.boards or s.waiting.items.len > patience) {
                        s.behind = true;
                        if (s.waiting.items.len == 0) t.mend(s);
                        continue;
                    }
                    s.after = about.seq;
                    if (!s.wants(about)) continue;
                    if (frame.items.len == 0) {
                        const head = "event: change\nid: {d}\ndata: ";
                        const size = std.fmt.count(head, .{about.seq}) + e.payload.len + 2;
                        frame.print(gpa, "{x}\r\n" ++ head ++ "{s}\n\n\r\n", .{ size, about.seq, e.payload }) catch {
                            frame.clearRetainingCapacity();
                            s.behind = true;
                            continue;
                        };
                    }
                    t.send(s, frame.items);
                }
            },
        }
    }

    fn mendEverybody(t: *Streams, comptime why: enum { doubted, behind }) void {
        var i = t.all.items.len;
        while (i > 0) {
            i -= 1;
            const s = t.all.items[i];
            @field(s, @tagName(why)) = true;
            // Nothing more may be said to somebody whose access may have ended.
            if (why == .doubted or s.waiting.items.len == 0) t.mend(s);
        }
    }

    /// Hands a stream to those who can use the database.
    fn mend(t: *Streams, s: *Stream) void {
        t.forget(s);
        s.checks = t.news.checks;
        s.gaps = t.news.gaps;
        t.adopt(s);
    }

    fn forget(t: *Streams, s: *Stream) void {
        t.control(linux.EPOLL.CTL_DEL, s.socket.socket.handle, 0, null) catch {};
        _ = t.all.swapRemove(s.place);
        if (s.place < t.all.items.len) t.all.items[s.place].place = s.place;
    }

    fn welcomeBack(t: *Streams, s: *Stream) void {
        s.place = t.all.items.len;
        t.all.append(t.app.gpa, s) catch return close(s);
        t.control(linux.EPOLL.CTL_ADD, s.socket.socket.handle, linux.EPOLL.IN | linux.EPOLL.RDHUP, s) catch {
            _ = t.all.pop();
            return close(s);
        };
        // Something may have happened in the meantime.
        if (s.after < t.last or s.gaps < t.news.gaps) s.behind = true;
        if (s.checks < t.news.checks) s.doubted = true;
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
        if (s.over or s.behind or s.waiting.items.len > 0) return;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(t.app.gpa);
        t.app.boards.signs.news(t.app.io, s.reader(), t.signs, &out) catch return t.end(s);
        s.signs = @max(s.signs, t.signs);
        if (out.items.len > 0) t.send(s, out.items);
    }

    fn send(t: *Streams, s: *Stream, bytes: []const u8) void {
        if (s.waiting.items.len > 0) {
            s.waiting.appendSlice(t.app.gpa, bytes) catch return t.end(s);
            return if (!s.count()) t.end(s);
        }
        const sent = put(s, bytes) catch return t.end(s);
        s.said = now(t.app.io);
        if (sent == bytes.len) return;
        s.waiting.appendSlice(t.app.gpa, bytes[sent..]) catch return t.end(s);
        if (!s.count()) return t.end(s);
        t.control(linux.EPOLL.CTL_MOD, s.socket.socket.handle, linux.EPOLL.IN | linux.EPOLL.RDHUP | linux.EPOLL.OUT, s) catch t.end(s);
    }

    /// Sends what was waiting, as far as the connection takes it.
    fn push(t: *Streams, s: *Stream) void {
        const sent = put(s, s.waiting.items) catch return t.end(s);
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
            return t.app.lobby.enter(Connection.new(t.app.gpa, socket) catch return socket.close(t.app.io));
        }
        if (s.behind) t.mend(s) else t.tellSigns(s);
    }

    fn put(s: *Stream, bytes: []const u8) !usize {
        const n = linux.sendto(s.socket.socket.handle, bytes.ptr, bytes.len, linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL, null, 0);
        return switch (linux.errno(n)) {
            .SUCCESS => n,
            .AGAIN, .INTR => 0,
            else => error.Gone,
        };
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
