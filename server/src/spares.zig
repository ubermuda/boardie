//! Threads that are done with a request, and wait for the next one. The one that was done last goes first.
//! So a few threads do nearly all of the work, and those that only a crowd needed give back the memory
//! that their stack took. Otherwise each thread there ever was ends up with a stack as deep as the
//! deepest request.
const std = @import("std");
const Io = std.Io;
const Connection = @import("lobby.zig").Connection;
const Spares = @This();

lock: Io.Mutex = .init,
first: ?*Spare = null,

/// How long a thread waits.
const patience: Io.Duration = .fromSeconds(5);

const Spare = struct {
    next: ?*Spare,
    given: ?*Connection = null,
    rung: Io.Event = .unset,
};

/// Gives a connection to a thread that waits, if there is one.
pub fn give(x: *Spares, io: Io, c: *Connection) bool {
    x.lock.lockUncancelable(io);
    defer x.lock.unlock(io);
    const s = x.first orelse return false;
    x.first = s.next;
    s.given = c;
    // It takes the lock before it goes on, so it is still there after this.
    s.rung.set(io);
    return true;
}

/// Waits for a connection. When none comes, the thread can go.
pub fn wait(x: *Spares, io: Io, time: Io.Duration) ?*Connection {
    var s: Spare = .{ .next = null };
    {
        x.lock.lockUncancelable(io);
        defer x.lock.unlock(io);
        s.next = x.first;
        x.first = &s;
    }
    s.rung.waitTimeout(io, .{ .duration = .{ .raw = time, .clock = .awake } }) catch {};
    x.lock.lockUncancelable(io);
    defer x.lock.unlock(io);
    if (s.given == null) {
        var at = &x.first;
        while (at.* != &s) at = &at.*.?.next;
        at.* = s.next;
    }
    return s.given;
}

pub fn next(x: *Spares, io: Io) ?*Connection {
    return x.wait(io, patience);
}

extern "c" fn pthread_getattr_np(thread: std.c.pthread_t, attr: *std.c.pthread_attr_t) c_int;
extern "c" fn pthread_attr_getstack(attr: *const std.c.pthread_attr_t, lowest: *usize, size: *usize) c_int;
extern "c" fn pthread_attr_destroy(attr: *std.c.pthread_attr_t) c_int;

/// Gives back what this thread's stack took and doesn't use now.
pub noinline fn shed() void {
    var attr: std.c.pthread_attr_t = undefined;
    if (pthread_getattr_np(std.c.pthread_self(), &attr) != 0) return;
    defer _ = pthread_attr_destroy(&attr);
    var lowest: usize, var size: usize = .{ 0, 0 };
    if (pthread_attr_getstack(&attr, &lowest, &size) != 0) return;
    const page = std.heap.pageSize();
    const from = std.mem.alignForward(usize, lowest, page);
    // What is just below is for the calls from here.
    const to = std.mem.alignBackward(usize, @frameAddress() -| (16 << 10), page);
    if (to > from and to < lowest + size) _ = std.os.linux.madvise(@ptrFromInt(from), to - from, std.os.linux.MADV.DONTNEED);
}

test "the last one goes first" {
    const t = std.testing;
    const io = t.io;
    var x: Spares = .{};
    var connections: [2]Connection = undefined;
    try t.expect(!x.give(io, &connections[0]));
    try t.expectEqual(null, x.wait(io, .fromMilliseconds(1)));
    try t.expectEqual(null, x.first);
    var got: [2]Io.Future(?*Connection) = undefined;
    for (&got) |*g| {
        const before = x.first;
        g.* = try io.concurrent(wait, .{ &x, io, Io.Duration.fromSeconds(60) });
        while (true) : (try io.sleep(.fromMilliseconds(1), .awake)) {
            x.lock.lockUncancelable(io);
            defer x.lock.unlock(io);
            if (x.first != before) break;
        }
    }
    try t.expect(x.give(io, &connections[0]));
    try t.expectEqual(&connections[0], got[1].await(io));
    try t.expect(x.give(io, &connections[1]));
    try t.expectEqual(&connections[1], got[0].await(io));
}

test shed {
    const t = std.testing;
    const Deep = struct {
        /// Uses much of a stack, and says where it was.
        noinline fn go() [*]const u8 {
            var room: [500 << 10]u8 = undefined;
            for (0..room.len / 4096) |i| @as(*volatile u8, &room[i * 4096]).* = 1;
            return @ptrFromInt(std.mem.alignForward(usize, @intFromPtr(&room), 4096));
        }

        /// How many of its pages are in memory: before it is given back, and after.
        fn run(found: *[2]usize) void {
            const at = go();
            found[0] = inMemory(at);
            shed();
            found[1] = inMemory(at);
        }

        fn inMemory(at: [*]const u8) usize {
            var pages: [100]u8 = undefined;
            _ = std.os.linux.syscall3(.mincore, @intFromPtr(at), pages.len * 4096, @intFromPtr(&pages));
            var n: usize = 0;
            for (pages) |p| n += p & 1;
            return n;
        }
    };
    var found: [2]usize = undefined;
    const thread = try std.Thread.spawn(.{ .stack_size = 1 << 20 }, Deep.run, .{&found});
    thread.join();
    try t.expectEqual([2]usize{ 100, 0 }, found);
}
