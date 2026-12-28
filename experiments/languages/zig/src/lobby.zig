//! Connections that wait: for a request, for the rest of one, or until an answer was taken. One thread
//! takes care of all of them, so whoever sends nothing, or stops halfway, keeps no thread from others.
//! When there are too many, those who waited longest have to go, and somebody new still gets in.
const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const main = @import("main.zig");
const App = main.App;
const rules = @import("rules.zig");
const lanes = @import("lanes.zig");
const Patient = @import("patient.zig").Patient;
const Body = @import("body.zig").Body;

/// What the lines before a request take at most.
pub const max_head = 16 << 10;
/// A request with more than this doesn't wait here until it is complete. It is all that somebody unknown
/// may send, so only those who are known can keep a thread waiting.
pub const max_small = 64 << 10;
/// Somebody could send a small request in a great many pieces.
const max_pieces = 4 * max_small;
/// Whoever takes an answer slowly can do so as long as they want, but at least this much each minute.
/// Otherwise they left, or only want to use up the memory. An answer that others wait for has to go faster.
const least_taken = 32 << 10;
const most_kept = 120_000;
/// What requests may take together that are unfinished or wait for their turn, and answers that nobody
/// took yet.
const max_waiting = 32 << 20;
const max_sending = 96 << 20;

pub const Connection = struct {
    stream: Io.net.Stream,
    /// What came in and wasn't used yet.
    got: std.ArrayList(u8) = .empty,
    scan: Scan = .{},
    /// The rest of the answer: first this, then something that is always there, then a file.
    rest: std.ArrayList(u8) = .empty,
    sent: usize = 0,
    /// What the connection took in all.
    taken: u64 = 0,
    still: []const u8 = "",
    file: ?struct { from: Io.File, at: i64, end: u64 } = null,
    /// Whether it ends after that.
    last: bool = false,
    /// When the request was first answered, in ms. When there is too much to do for others, it starts
    /// again a little later.
    asked: ?i64 = null,
    later: bool = false,
    /// Whether that was because it takes very much memory, and whether it is its turn.
    needs_much: bool = false,
    big: bool = false,
    /// How often there still wasn't enough then.
    tries: u8 = 0,
    /// What it has of the share of whoever sends the requests, until they took the answer.
    part: lanes.Part,

    // Only the thread of the lobby uses these.
    place: ?Place = null,
    since: i64 = 0,
    /// When it began to send its answer, and what had arrived when that was last looked at.
    began: i64 = 0,
    seen: u64 = 0,
    counted: usize = 0,
    before: ?*Connection = null,
    after: ?*Connection = null,

    pub fn new(app: *App, stream: Io.net.Stream) Allocator.Error!*Connection {
        const c = try app.gpa.create(Connection);
        c.* = .{ .stream = stream, .part = .{ .lanes = &app.lanes, .from = app.made.allocator() } };
        return c;
    }

    /// Forgets everything but the connection itself.
    pub fn free(c: *Connection, app: *App) void {
        app.sent(c);
        if (c.file) |f| f.from.close(app.io);
        c.got.deinit(app.gpa);
        c.rest.deinit(app.gpa);
        app.gpa.destroy(c);
    }

    pub fn close(c: *Connection, app: *App) void {
        c.stream.close(app.io);
        c.free(app);
    }

    /// Closes it without waiting until the rest was sent. Whoever takes nothing would keep that in the
    /// system's memory.
    fn drop(c: *Connection, app: *App) void {
        const linger: std.posix.linger = .{ .onoff = 1, .linger = 0 };
        std.posix.setsockopt(c.stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&linger)) catch {};
        c.close(app);
    }

    pub fn look(c: *Connection) Scan.Found {
        return c.scan.look(c.got.items);
    }

    /// Reads what has come in, without waiting for more. False when nothing is left to wait for.
    pub fn fill(c: *Connection, gpa: Allocator, room: []u8) bool {
        const news = c.receive(room) orelse return false;
        c.got.appendSlice(gpa, news) catch return false;
        return true;
    }

    fn receive(c: *Connection, room: []u8) ?[]u8 {
        const n = linux.recvfrom(c.stream.socket.handle, room.ptr, room.len, linux.MSG.DONTWAIT, null, null);
        switch (linux.errno(n)) {
            .SUCCESS => {},
            .AGAIN, .INTR => return room[0..0],
            else => return null,
        }
        return if (n == 0) null else room[0..n];
    }

    pub fn answering(c: *const Connection) bool {
        return c.sent < c.rest.items.len or c.still.len > 0 or c.file != null;
    }

    /// Sends what the connection takes. More can follow with the next call.
    fn put(c: *Connection, bytes: []const u8, more: bool) error{WriteFailed}!usize {
        var sent: usize = 0;
        while (sent < bytes.len) {
            const n = linux.sendto(c.stream.socket.handle, bytes[sent..].ptr, bytes.len - sent, linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL | if (more) @as(u32, linux.MSG.MORE) else 0, null, 0);
            switch (linux.errno(n)) {
                .SUCCESS => sent += n,
                .INTR => {},
                .AGAIN => break,
                else => return error.WriteFailed,
            }
        }
        c.taken += sent;
        return sent;
    }

    /// What arrived at the other side.
    fn arrived(c: *const Connection) u64 {
        var left: c_int = 0;
        if (linux.errno(linux.ioctl(c.stream.socket.handle, linux.SIOCOUTQ, @intFromPtr(&left))) != .SUCCESS) return 0;
        return c.taken -| @as(u64, @intCast(@max(0, left)));
    }

    /// Goes on with the answer, as far as the connection takes it.
    pub fn push(c: *Connection, app: *App) error{WriteFailed}!void {
        if (c.sent < c.rest.items.len) {
            c.sent += try c.put(c.rest.items[c.sent..], false);
            if (c.sent < c.rest.items.len) return;
        }
        c.rest.clearAndFree(app.gpa);
        c.sent = 0;
        if (c.still.len > 0) {
            c.still = c.still[try c.put(c.still, false)..];
            if (c.still.len > 0) return;
        }
        const f = if (c.file) |*f| f else return;
        // For this call, only the socket itself can say not to wait. Everything else expects one that does.
        const socket = c.stream.socket.handle;
        const flags = linux.fcntl(socket, linux.F.GETFL, 0);
        const no_wait: u32 = @bitCast(linux.O{ .NONBLOCK = true });
        if (linux.errno(flags) != .SUCCESS or linux.errno(linux.fcntl(socket, linux.F.SETFL, flags | no_wait)) != .SUCCESS) return error.WriteFailed;
        defer _ = linux.fcntl(socket, linux.F.SETFL, flags);
        // Not all at once, because others wait too.
        var turns: usize = 4;
        while (f.at < f.end and turns > 0) : (turns -= 1) {
            const n = linux.sendfile(socket, f.from.handle, &f.at, @intCast(@min(f.end - @as(u64, @intCast(f.at)), 256 << 10)));
            switch (linux.errno(n)) {
                .SUCCESS => {
                    if (n == 0) return error.WriteFailed; // the file is shorter than it was
                    c.taken += n;
                },
                .INTR => {},
                .AGAIN => return,
                else => return error.WriteFailed,
            }
        }
        if (f.at < f.end) return;
        f.from.close(app.io);
        c.file = null;
    }
};

/// Writes an answer. What the connection doesn't take at once stays with it, so this never waits.
pub const Outgoing = struct {
    c: *Connection,
    gpa: Allocator,
    /// Something that is always there, which doesn't have to be copied.
    still: []const u8 = "",
    sent: bool = false,
    /// Whether the request can't wait any longer for others, and whether it saved something.
    last_try: bool = false,
    again: bool = false,
    saved: bool = false,
    from: ?*const Patient = null,
    writer: Io.Writer,

    /// Whether the request can start again later: nothing came of it yet, and all that was read is
    /// still there.
    pub fn canWait(o: *const Outgoing, r: *const rules.Request) bool {
        return !o.last_try and !o.began() and !r.saved and !(o.from orelse return false).used;
    }

    pub fn began(o: *const Outgoing) bool {
        return o.sent or o.writer.end > 0;
    }

    pub fn init(c: *Connection, gpa: Allocator, buffer: []u8) Outgoing {
        return .{ .c = c, .gpa = gpa, .writer = .{ .vtable = &.{ .drain = drain }, .buffer = buffer } };
    }

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const o: *Outgoing = @alignCast(@fieldParentPtr("writer", w));
        const last = data[data.len - 1];
        var total: usize = last.len * splat;
        for (data[0 .. data.len - 1]) |x| total += x.len;
        try o.put(w.buffered(), total > 0);
        w.end = 0;
        for (data[0 .. data.len - 1]) |x| try o.put(x, false);
        for (0..splat) |_| try o.put(last, false);
        return total;
    }

    fn put(o: *Outgoing, bytes: []const u8, more: bool) Io.Writer.Error!void {
        const c = o.c;
        o.sent = true;
        const sent = if (c.answering()) 0 else try c.put(bytes, more);
        const left = bytes[sent..];
        if (left.len == 0) return;
        if (c.still.len > 0) return error.WriteFailed;
        const from = @intFromPtr(o.still.ptr);
        if (@intFromPtr(left.ptr) >= from and @intFromPtr(left.ptr) + left.len <= from + o.still.len) {
            c.still = left;
        } else c.rest.appendSlice(o.gpa, left) catch return error.WriteFailed;
    }
};

/// Finds out whether a request is complete. It goes on where it stopped, because somebody could send
/// one byte at a time. What is wrong with a request is for whoever answers it.
pub const Scan = struct {
    pub const Found = enum {
        more,
        /// Complete, or too large to wait for here, or wrong.
        ready,
        /// Not worth an answer.
        bad,
    };

    at: usize = 0,
    /// How long the lines before the body are, once they are complete.
    head: usize = 0,
    body: union(enum) { wrong, sized: u64, pieces } = .wrong,
    /// Whether the sender waits until they are told to go on.
    asks: bool = false,
    pieces: usize = 0,

    pub fn look(s: *Scan, got: []const u8) Found {
        if (s.head == 0) {
            const end = std.mem.findPos(u8, got, s.at, "\r\n\r\n") orelse {
                s.at = got.len -| 3;
                return if (got.len >= max_head) .bad else .more;
            };
            s.head = end + 4;
            s.at = s.head;
            if (s.head > max_head) return .bad;
            s.read(got[0..s.head]);
        }
        switch (s.body) {
            .wrong => return .ready,
            .sized => |n| return if (n > max_small or got.len - s.head >= n) .ready else .more,
            .pieces => {},
        }
        while (true) {
            if (got.len > max_pieces) return .bad;
            if (got.len <= s.at) return .more;
            const line = std.mem.findPos(u8, got, s.at, "\r\n") orelse return if (got.len - s.at > 4096) .ready else .more;
            const n = Body.size(got[s.at..line]) catch return .ready;
            if (n == 0) {
                if (std.mem.findPos(u8, got, line, "\r\n\r\n") != null) return .ready;
                return if (got.len - line > 4096) .ready else .more;
            }
            if (n > max_small) return .ready;
            s.pieces += @intCast(n);
            if (s.pieces > max_small) return .ready;
            s.at = line + 2 + @as(usize, @intCast(n)) + 2;
        }
    }

    fn read(s: *Scan, head: []const u8) void {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        _ = lines.first();
        s.body = .{ .sized = 0 };
        var said = false;
        while (lines.next()) |line| {
            if (main.Headers.of(line, "content-length")) |x| {
                s.body = if (said) .wrong else if (std.fmt.parseInt(u64, x, 10)) |n| .{ .sized = n } else |_| .wrong;
                said = true;
            } else if (main.Headers.of(line, "transfer-encoding") != null) {
                s.body = if (said) .wrong else .pieces;
                said = true;
            } else if (main.Headers.of(line, "expect") != null) s.asks = true;
            if (s.body == .wrong) return;
        }
    }
};

/// Why a connection waits, and for how long it may, in ms.
const Place = enum {
    /// For a request.
    idle,
    /// For the rest of one.
    partial,
    /// For a thread that is free.
    ready,
    /// To start again.
    later,
    /// Until the answer was taken.
    sending,
    /// Until the other side ends it too. Closing while something is still coming in would also throw
    /// away the answer, before it is read.
    leaving,

    fn most(p: Place) i64 {
        return switch (p) {
            .idle => 120_000,
            .partial, .ready => 30_000,
            .later => 50,
            .sending => 60_000,
            .leaving => 5_000,
        };
    }

    fn events(p: Place) u32 {
        return switch (p) {
            .sending => linux.EPOLL.OUT,
            .ready => 0,
            // Whoever sent it may leave.
            .later => linux.EPOLL.RDHUP,
            else => linux.EPOLL.IN | linux.EPOLL.RDHUP,
        };
    }
};

const Line = struct {
    first: ?*Connection = null,
    last: ?*Connection = null,
    /// What they keep in memory.
    size: usize = 0,

    fn add(l: *Line, c: *Connection) void {
        c.before = l.last;
        c.after = null;
        if (l.last) |x| x.after = c else l.first = c;
        l.last = c;
        c.counted = c.got.capacity + c.rest.capacity;
        l.size += c.counted;
        if (c.place == .sending) if (c.part.share) |s| {
            s.unsent += c.counted;
        };
    }

    fn remove(l: *Line, c: *Connection) void {
        if (c.before) |x| x.after = c.after else l.first = c.after;
        if (c.after) |x| x.before = c.before else l.last = c.before;
        l.size -= c.counted;
        if (c.place == .sending) if (c.part.share) |s| {
            s.unsent -= c.counted;
        };
    }

    fn recount(l: *Line, c: *Connection) void {
        l.size -= c.counted;
        c.counted = c.got.capacity + c.rest.capacity;
        l.size += c.counted;
    }
};

pub const Lobby = struct {
    app: *App,
    group: *Io.Group,
    poll: i32,
    bell: i32,
    /// How many can wait at a time.
    most: usize,
    count: usize = 0,
    lines: std.EnumArray(Place, Line) = .initFill(.{}),
    /// Those who come in, from other threads.
    door: ?*Connection = null,
    lock: Io.Mutex = .init,
    /// Answers that weren't taken yet.
    sending: std.atomic.Value(u32) = .init(0),
    /// Whether a request waits for a thread.
    waiting: std.atomic.Value(bool) = .init(false),
    room: [64 << 10]u8 = undefined,

    pub fn start(app: *App, group: *Io.Group, most: usize) !*Lobby {
        const b = try app.gpa.create(Lobby);
        const poll = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        const bell = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(poll) != .SUCCESS or linux.errno(bell) != .SUCCESS) return error.SystemResources;
        b.* = .{ .app = app, .group = group, .poll = @intCast(poll), .bell = @intCast(bell), .most = most };
        try b.control(linux.EPOLL.CTL_ADD, b.bell, linux.EPOLL.IN, null);
        try group.concurrent(app.io, run, .{b});
        return b;
    }

    /// Takes over a connection.
    pub fn enter(b: *Lobby, c: *Connection) void {
        if (c.answering()) _ = b.sending.fetchAdd(1, .acq_rel);
        const io = b.app.io;
        const empty = empty: {
            b.lock.lockUncancelable(io);
            defer b.lock.unlock(io);
            c.after = b.door;
            b.door = c;
            break :empty c.after == null;
        };
        if (empty) b.ring();
    }

    fn ring(b: *Lobby) void {
        const one: u64 = 1;
        _ = linux.write(b.bell, std.mem.asBytes(&one), 8);
    }

    fn control(b: *Lobby, what: u32, fd: i32, events: u32, c: ?*Connection) !void {
        var e: linux.epoll_event = .{ .events = events, .data = .{ .ptr = @intFromPtr(c) } };
        if (linux.errno(linux.epoll_ctl(b.poll, what, fd, &e)) != .SUCCESS) return error.SystemResources;
    }

    fn now(b: *const Lobby) i64 {
        return Io.Clock.awake.now(b.app.io).toMilliseconds();
    }

    fn run(b: *Lobby) void {
        while (true) {
            var events: [256]linux.epoll_event = undefined;
            const n = linux.epoll_wait(b.poll, &events, events.len, b.patience());
            // Only the connection of each event may end here: the others can still be in the list.
            if (linux.errno(n) == .SUCCESS) for (events[0..n]) |e| {
                if (e.data.ptr == 0) {
                    var x: u64 = 0;
                    _ = linux.read(b.bell, std.mem.asBytes(&x), 8);
                } else b.hear(@ptrFromInt(e.data.ptr));
            };
            b.serve();
            b.welcome();
            b.clear();
        }
    }

    /// How long nothing has to be done, in ms.
    fn patience(b: *Lobby) i32 {
        const time = b.now();
        var least: i64 = std.time.ms_per_min;
        for (std.enums.values(Place)) |p| if (b.lines.get(p).first) |c| {
            least = @min(least, c.since + p.most() - time);
        };
        return @intCast(@max(0, least));
    }

    /// Lets those in who came from other threads, in the order in which they came.
    fn welcome(b: *Lobby) void {
        const io = b.app.io;
        var first: ?*Connection = null;
        {
            b.lock.lockUncancelable(io);
            defer b.lock.unlock(io);
            var c = b.door;
            b.door = null;
            while (c) |x| {
                c = x.after;
                x.after = first;
                first = x;
            }
        }
        while (first) |c| {
            first = c.after;
            b.settle(c);
        }
    }

    /// Finds the place of a connection that has none, or gives it to a thread.
    fn settle(b: *Lobby, c: *Connection) void {
        if (c.answering()) return b.wait(c, .sending);
        if (c.later) {
            c.later = false;
            return b.wait(c, .later);
        }
        if (c.last) {
            c.got.clearAndFree(b.app.gpa);
            _ = linux.shutdown(c.stream.socket.handle, linux.SHUT.WR);
            return b.wait(c, .leaving);
        }
        switch (c.look()) {
            .bad => c.close(b.app),
            .ready => b.dispatch(c),
            .more => {
                if (c.got.items.len > 0) return b.wait(c, .partial);
                c.got.clearAndFree(b.app.gpa);
                b.wait(c, .idle);
            },
        }
    }

    fn wait(b: *Lobby, c: *Connection, p: Place) void {
        b.control(linux.EPOLL.CTL_ADD, c.stream.socket.handle, p.events(), c) catch {
            if (c.answering()) _ = b.sending.fetchSub(1, .acq_rel);
            return c.close(b.app);
        };
        b.count += 1;
        c.place = p;
        c.since = b.now();
        if (p == .sending) {
            c.began = c.since;
            c.seen = c.arrived();
        }
        b.lines.getPtr(p).add(c);
    }

    fn remove(b: *Lobby, c: *Connection) void {
        b.control(linux.EPOLL.CTL_DEL, c.stream.socket.handle, 0, null) catch {};
        b.lines.getPtr(c.place.?).remove(c);
        if (c.place == .sending) _ = b.sending.fetchSub(1, .acq_rel);
        c.place = null;
        b.count -= 1;
    }

    fn end(b: *Lobby, c: *Connection) void {
        const sending = c.place == .sending;
        b.remove(c);
        if (sending) c.drop(b.app) else c.close(b.app);
    }

    fn hear(b: *Lobby, c: *Connection) void {
        const gpa = b.app.gpa;
        switch (c.place.?) {
            .sending => {
                c.push(b.app) catch return b.end(c);
                if (c.answering()) return;
                b.remove(c);
                b.app.sent(c);
                b.settle(c);
            },
            .ready, .later => b.end(c), // it broke, or they left
            .leaving => if (c.receive(&b.room) == null) b.end(c),
            .idle, .partial => {
                if (!c.fill(gpa, &b.room)) return b.end(c);
                switch (c.look()) {
                    .bad => b.end(c),
                    .ready => {
                        b.remove(c);
                        b.dispatch(c);
                    },
                    .more => {
                        if (c.got.items.len == 0) return;
                        if (c.scan.asks) {
                            c.scan.asks = false;
                            _ = c.put("HTTP/1.1 100 Continue\r\n\r\n", false) catch return b.end(c);
                        }
                        if (c.place == .partial) return b.lines.getPtr(.partial).recount(c);
                        b.lines.getPtr(.idle).remove(c);
                        c.place = .partial;
                        c.since = b.now();
                        b.lines.getPtr(.partial).add(c);
                    },
                }
            },
        }
    }

    /// Gives a request to a thread, or lets it wait for one.
    fn dispatch(b: *Lobby, c: *Connection) void {
        if (b.give(c)) return;
        b.wait(c, .ready);
        b.waiting.store(true, .release);
    }

    /// After this, only the other thread may use the connection.
    fn give(b: *Lobby, c: *Connection) bool {
        const app = b.app;
        if (app.open.load(.acquire) < main.max_threads) {
            _ = app.open.fetchAdd(1, .acq_rel);
            if (app.spares.give(app.io, c)) return true;
            if (b.group.concurrent(app.io, App.connections, .{ app, c })) return true else |_| {}
            _ = app.open.fetchSub(1, .acq_rel);
        }
        return false;
    }

    /// Another thread says that it is done.
    pub fn next(b: *Lobby) void {
        if (b.waiting.load(.acquire)) b.ring();
    }

    fn serve(b: *Lobby) void {
        const line = b.lines.getPtr(.ready);
        while (b.app.open.load(.acquire) < main.max_threads) {
            const c = line.first orelse break;
            b.remove(c);
            if (b.give(c)) continue;
            b.wait(c, .ready);
            break;
        }
        b.waiting.store(line.first != null, .release);
        // A thread may have been done just before that.
        if (line.first != null and b.app.open.load(.acquire) < main.max_threads) b.ring();
    }

    /// Lets a connection wait once more where it is.
    fn again(b: *Lobby, c: *Connection, time: i64) void {
        const line = b.lines.getPtr(c.place.?);
        line.remove(c);
        c.since = time;
        line.add(c);
    }

    /// The oldest answer of whoever has the most that wasn't taken yet.
    fn greediest(b: *Lobby) *Connection {
        var found = b.lines.get(.sending).first.?;
        var most: usize = 0;
        var next_one: ?*Connection = found;
        while (next_one) |c| : (next_one = c.after) {
            const size = if (c.part.share) |s| s.unsent else c.counted;
            if (size > most) found, most = .{ c, size };
        }
        return found;
    }

    /// Whether somebody still takes their answer. Others may wait for what it keeps.
    fn goesOn(c: *Connection, time: i64) bool {
        const before = c.seen;
        c.seen = c.arrived();
        return c.seen >= before + least_taken and (time - c.began < most_kept or !(c.big or c.part.has.get(.files) > 0));
    }

    /// Ends what took too long, and when there is too much, what has waited longest.
    fn clear(b: *Lobby) void {
        const time = b.now();
        for (std.enums.values(Place)) |p| {
            while (b.lines.get(p).first) |c| if (time - c.since < p.most()) break else if (p == .later) {
                // Starting again would be in vain while there is still too much of theirs.
                if (c.part.waits) |what| if (time - c.asked.? < main.patience and b.app.lanes.full(c.part.whose.?, what)) {
                    b.again(c, time);
                    continue;
                };
                b.remove(c);
                b.dispatch(c);
            } else if (p == .ready) {
                b.remove(c);
                _ = c.put("HTTP/1.1 503 Service Unavailable\r\ncontent-length: 0\r\nretry-after: 5\r\nconnection: close\r\n\r\n", false) catch {};
                c.last = true;
                b.settle(c);
            } else if (p == .sending and goesOn(c, time)) {
                b.again(c, time);
            } else b.end(c);
        }
        for ([_]Place{ .partial, .later, .ready }) |p| while (b.lines.get(p).first) |c| {
            if (b.lines.get(.partial).size + b.lines.get(.later).size + b.lines.get(.ready).size <= max_waiting) break;
            b.end(c);
        };
        while (b.lines.get(.sending).size > max_sending) b.end(b.greediest());
        while (b.count > b.most) {
            var oldest: ?*Connection = null;
            for (std.enums.values(Place)) |p| if (b.lines.get(p).first) |c| {
                if (oldest == null or c.since < oldest.?.since) oldest = c;
            };
            b.end(oldest.?);
        }
    }
};

test Scan {
    const t = std.testing;
    const post = "POST / HTTP/1.1\r\nHost: x\r\n";
    const chunked = post ++ "Transfer-Encoding: chunked\r\n\r\n";
    const large: [max_small + 1]u8 = @splat('a');
    for ([_]struct { []const u8, Scan.Found }{
        .{ "", .more },
        .{ "GET / HTTP/1.1\r\n\r", .more },
        .{ "GET / HTTP/1.1\r\n\r\n", .ready },
        .{ post ++ "Content-Length: 3\r\n\r\nab", .more },
        .{ post ++ "Content-Length: 3\r\n\r\nabc", .ready },
        .{ post ++ "Content-Length: 65537\r\n\r\n", .ready }, // not waited for here
        .{ post ++ "Content-Length: 99999999999999999999999\r\n\r\n", .ready }, // wrong
        .{ post ++ "Content-Length: 3\r\nContent-Length: 3\r\n\r\n", .ready },
        .{ chunked, .more },
        .{ chunked ++ "3\r\nabc\r\n", .more },
        .{ chunked ++ "3\r\nabc\r\n0\r\n", .more },
        .{ chunked ++ "3\r\nabc\r\n0\r\n\r\n", .ready },
        .{ chunked ++ "3\r\nabc\r\n0\r\nafter: all\r\n", .more },
        .{ chunked ++ "3\r\nabc\r\n0\r\nafter: all\r\n\r\n", .ready },
        .{ chunked ++ "ffffffffffffffff\r\n", .ready },
        .{ chunked ++ "x", .more },
        .{ chunked ++ "x\r\n", .ready },
        .{ chunked ++ "10001\r\n", .ready },
        .{ "GET / HTTP/1.1\r\na: " ++ large, .bad },
        .{ chunked ++ large, .ready },
    }) |x| {
        // At once, and byte for byte.
        var s: Scan = .{};
        try t.expectEqual(x[1], s.look(x[0]));
        var slow: Scan = .{};
        for (0..x[0].len) |i| if (slow.look(x[0][0..i]) != .more) break;
        try t.expectEqual(x[1], slow.look(x[0]));
    }
}
