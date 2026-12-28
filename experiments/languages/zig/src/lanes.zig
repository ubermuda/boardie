//! What each person can have under way at a time, so that nobody takes it from the others. Agents and
//! scripts have a share of their own next to their person's, because people never wait for them. See
//! ADR-021.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const What = enum {
    /// Requests that only read, until their answer was taken.
    reading,
    /// Requests that send something.
    sending,
    /// Live updates.
    streams,
    /// Each reads all cards that somebody can see.
    searches,
    /// Pages of others that are asked for their title, which can take them long.
    titles,
    /// Files that are arriving.
    uploads,
    /// Bytes of files that agents read, until the answer was taken.
    files,
    /// Whether an answer that takes very much memory is under way.
    large,

    fn most(w: What) usize {
        return switch (w) {
            .reading => 32,
            .sending => 32,
            .streams => 200,
            .searches => 2,
            .titles => 4,
            .uploads => 8,
            .files => 12 << 20,
            .large => 1,
        };
    }
};

/// The memory that the requests of one share can take while they are being answered. One that is large has
/// no limit here, but there is only one of those.
const most_made = 64 << 20;

pub const Key = [37]u8;

pub fn keyOf(person: []const u8, automated: bool) Key {
    var k: Key = undefined;
    k[0..36].* = person[0..36].*;
    k[36] = if (automated) 'a' else 'p';
    return k;
}

pub const Share = struct {
    lanes: *Lanes,
    key: Key,
    users: usize = 0,
    has: std.EnumArray(What, usize) = .initFill(0),
    made: std.atomic.Value(isize) = .init(0),
    /// Bytes of answers that weren't taken yet. Only for the lobby.
    unsent: usize = 0,

    /// Takes some of something, unless that is too much.
    pub fn take(s: *Share, what: What, n: usize) bool {
        const l = s.lanes;
        l.lock.lockUncancelable(l.io);
        defer l.lock.unlock(l.io);
        const has = s.has.getPtr(what);
        if (has.* + n > what.most()) return false;
        has.* += n;
        return true;
    }

    pub fn give(s: *Share, what: What, n: usize) void {
        const l = s.lanes;
        l.lock.lockUncancelable(l.io);
        defer l.lock.unlock(l.io);
        s.has.getPtr(what).* -= n;
    }

    pub fn leave(s: *Share) void {
        const l = s.lanes;
        l.lock.lockUncancelable(l.io);
        defer l.lock.unlock(l.io);
        s.users -= 1;
        if (s.users > 0) return;
        _ = l.all.remove(s.key);
        l.gpa.destroy(s);
    }
};

/// The shares of those who have something under way.
pub const Lanes = struct {
    gpa: Allocator,
    io: Io,
    all: std.AutoHashMapUnmanaged(Key, *Share) = .empty,
    lock: Io.Mutex = .init,

    /// The share of somebody, who leaves it again.
    pub fn enter(l: *Lanes, key: Key) Allocator.Error!*Share {
        l.lock.lockUncancelable(l.io);
        defer l.lock.unlock(l.io);
        const found = try l.all.getOrPut(l.gpa, key);
        if (!found.found_existing) {
            errdefer _ = l.all.remove(key);
            const new = try l.gpa.create(Share);
            new.* = .{ .lanes = l, .key = key };
            found.value_ptr.* = new;
        }
        const s = found.value_ptr.*;
        s.users += 1;
        return s;
    }

    /// Whether waiting for a little more of something is still in vain.
    pub fn full(l: *Lanes, key: Key, what: What) bool {
        l.lock.lockUncancelable(l.io);
        defer l.lock.unlock(l.io);
        const s = l.all.get(key) orelse return false;
        return s.has.get(what) >= what.most();
    }
};

/// Things that each person does one at a time, and where they wait until the one before is done.
pub const Turns = struct {
    gpa: Allocator,
    io: Io,
    all: std.AutoHashMapUnmanaged(Key, *Turn) = .empty,
    lock: Io.Mutex = .init,

    pub const Turn = struct { key: Key, users: usize = 0, busy: Io.Mutex = .init };

    pub fn wait(l: *Turns, key: Key) Allocator.Error!*Turn {
        const mine = mine: {
            l.lock.lockUncancelable(l.io);
            defer l.lock.unlock(l.io);
            const found = try l.all.getOrPut(l.gpa, key);
            if (!found.found_existing) {
                errdefer _ = l.all.remove(key);
                found.value_ptr.* = try l.gpa.create(Turn);
                found.value_ptr.*.* = .{ .key = key };
            }
            found.value_ptr.*.users += 1;
            break :mine found.value_ptr.*;
        };
        mine.busy.lockUncancelable(l.io);
        return mine;
    }

    pub fn done(l: *Turns, mine: *Turn) void {
        mine.busy.unlock(l.io);
        l.lock.lockUncancelable(l.io);
        defer l.lock.unlock(l.io);
        mine.users -= 1;
        if (mine.users > 0) return;
        _ = l.all.remove(mine.key);
        l.gpa.destroy(mine);
    }
};

/// What one request has of the share of whoever sent it, and the memory it takes.
pub const Part = struct {
    lanes: *Lanes,
    /// Where the memory comes from.
    from: Allocator,
    share: ?*Share = null,
    has: std.EnumArray(What, usize) = .initFill(0),
    /// This can be below nothing, when it gives back what is left of an earlier one.
    made: isize = 0,
    /// Whose it was when it had to wait, and what for.
    whose: ?Key = null,
    waits: ?What = null,

    pub fn begin(p: *Part, key: Key) Allocator.Error!void {
        if (p.share) |s| {
            if (std.mem.eql(u8, &s.key, &key)) return;
            p.end();
        }
        const s = try p.lanes.enter(key);
        _ = s.made.fetchAdd(p.made, .monotonic);
        p.share = s;
    }

    /// Takes some of something, which stays with the request until its answer was taken. Those that nobody
    /// knows have no share.
    pub fn take(p: *Part, what: What, n: usize) bool {
        const s = p.share orelse return true;
        if (!s.take(what, n)) {
            p.whose, p.waits = .{ s.key, what };
            return false;
        }
        p.has.getPtr(what).* += n;
        return true;
    }

    /// Gives it back earlier.
    pub fn give(p: *Part, what: What) void {
        const has = p.has.getPtr(what);
        if (has.* > 0) p.share.?.give(what, has.*);
        has.* = 0;
    }

    /// Forgets the memory, once all of it was given back or kept for others.
    pub fn done(p: *Part) void {
        if (p.share) |s| _ = s.made.fetchSub(p.made, .monotonic);
        p.made = 0;
    }

    pub fn end(p: *Part) void {
        const s = p.share orelse return;
        for (std.enums.values(What)) |w| p.give(w);
        _ = s.made.fetchSub(p.made, .monotonic);
        p.share = null;
        s.leave();
    }

    pub fn allocator(p: *Part) Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grow(p: *Part, by: isize) bool {
        if (p.share) |s| {
            const all = s.made.fetchAdd(by, .monotonic) + by;
            if (by > 0 and all > most_made and p.has.get(.large) == 0) {
                _ = s.made.fetchSub(by, .monotonic);
                p.whose = s.key;
                return false;
            }
        }
        p.made += by;
        return true;
    }

    fn shrink(p: *Part, by: isize) void {
        _ = p.grow(-by);
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, at: usize) ?[*]u8 {
        const p: *Part = @ptrCast(@alignCast(ptr));
        if (!p.grow(@intCast(len))) return null;
        return p.from.rawAlloc(len, alignment, at) orelse {
            p.shrink(@intCast(len));
            return null;
        };
    }

    fn resize(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) bool {
        const p: *Part = @ptrCast(@alignCast(ptr));
        const more = @as(isize, @intCast(len)) - @as(isize, @intCast(memory.len));
        if (more > 0 and !p.grow(more)) return false;
        const done_ = p.from.rawResize(memory, alignment, len, at);
        if (done_ == (more < 0)) p.shrink(@intCast(@abs(more)));
        return done_;
    }

    fn remap(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) ?[*]u8 {
        const p: *Part = @ptrCast(@alignCast(ptr));
        const more = @as(isize, @intCast(len)) - @as(isize, @intCast(memory.len));
        if (more > 0 and !p.grow(more)) return null;
        const new = p.from.rawRemap(memory, alignment, len, at);
        if ((new != null) == (more < 0)) p.shrink(@intCast(@abs(more)));
        return new;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, at: usize) void {
        const p: *Part = @ptrCast(@alignCast(ptr));
        p.from.rawFree(memory, alignment, at);
        p.shrink(@intCast(memory.len));
    }
};

test Part {
    const t = std.testing;
    var l: Lanes = .{ .gpa = t.allocator, .io = t.io };
    defer l.all.deinit(t.allocator);
    const sam, const linda = .{ "0190a000-0000-7000-8000-000000000001", "0190a000-0000-7000-8000-000000000002" };
    var parts: [4]Part = @splat(.{ .lanes = &l, .from = t.allocator });
    const a, const b, const c, const d = .{ &parts[0], &parts[1], &parts[2], &parts[3] };
    try a.begin(keyOf(sam, false));
    try b.begin(keyOf(sam, false));
    try c.begin(keyOf(linda, false));
    try d.begin(keyOf(sam, true));
    try t.expect(a.take(.searches, 2));
    try t.expect(!b.take(.searches, 1));
    try t.expect(l.full(b.whose.?, b.waits.?));
    // Neither others nor their own agents wait for them.
    try t.expect(c.take(.searches, 2) and d.take(.searches, 2));
    a.give(.searches);
    try t.expect(b.take(.searches, 1));

    const memory = a.allocator();
    const big = try memory.alloc(u8, most_made);
    try t.expectError(error.OutOfMemory, b.allocator().alloc(u8, 1000));
    c.allocator().free(try c.allocator().alloc(u8, 1000));
    try t.expect(b.take(.large, 1));
    b.allocator().free(try b.allocator().alloc(u8, 1000));
    memory.free(big);
    try t.expectEqual(0, a.share.?.made.load(.monotonic));
    // What was taken before it was known who it is counts too.
    a.end();
    const early = try memory.alloc(u8, 1000);
    try a.begin(keyOf(sam, false));
    try t.expectEqual(1000, a.share.?.made.load(.monotonic));
    memory.free(early);
    for (&parts) |*p| {
        p.done();
        p.end();
    }
    try t.expectEqual(0, l.all.count());
}

test Turns {
    const t = std.testing;
    var l: Turns = .{ .gpa = t.allocator, .io = t.io };
    defer l.all.deinit(t.allocator);
    const one, const other = .{ try l.wait(@splat('a')), try l.wait(@splat('b')) };
    // Somebody's second waits, and nobody else's.
    var second = try t.io.concurrent(Turns.wait, .{ &l, @as(Key, @splat('a')) });
    l.done(other);
    l.done(one);
    l.done(try second.await(t.io));
    try t.expectEqual(0, l.all.count());
}
