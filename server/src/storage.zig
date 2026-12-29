//! Keeps one team from filling the disk that it shares with others. What is saved is added up in memory, and
//! only measured when that seems too much, so it costs nothing otherwise. See ADR-020.
const std = @import("std");
const Io = std.Io;
const rules = @import("rules.zig");
const m = @import("model.zig");
const R = *rules.Request;
const E = rules.Request.Error;

/// What anything in the database counts for besides its text, so that a great many small things can't take up
/// room without an end.
pub const row = 200;

/// Says how much a limit is, such as 1 GB.
pub fn size(a: std.mem.Allocator, mb: i64) std.mem.Allocator.Error![]const u8 {
    if (mb >= 1 << 10 and @rem(mb, 1 << 10) == 0) return std.fmt.allocPrint(a, "{d} GB", .{mb >> 10});
    return std.fmt.allocPrint(a, "{d} MB", .{mb});
}

/// Something for each team.
fn Each(comptime T: type) type {
    return struct {
        gpa: std.mem.Allocator,
        all: std.AutoHashMapUnmanaged([36]u8, *T) = .empty,
        lock: Io.Mutex = .init,

        fn of(x: *@This(), io: Io, owner: m.Id) std.mem.Allocator.Error!*T {
            x.lock.lockUncancelable(io);
            defer x.lock.unlock(io);
            const found = try x.all.getOrPut(x.gpa, owner[0..36].*);
            if (!found.found_existing) {
                errdefer x.all.removeByPtr(found.key_ptr);
                const new = try x.gpa.create(T);
                new.* = .{};
                found.value_ptr.* = new;
            }
            return found.value_ptr.*;
        }
    };
}

/// The most that a team can store.
pub const Limit = struct {
    /// In bytes. 0 is no limit.
    most: i64,
    /// The answer when there is no room.
    full: []const u8,
    each: Each(Used),

    const Used = struct {
        lock: Io.Mutex = .init,
        /// Never less than what this server saved. Nothing before it was measured.
        size: ?i64 = null,
        /// Still being saved.
        pending: i64 = 0,
        /// When it may be measured again, in ns.
        again: i96 = 0,
    };

    /// Room that is kept free until something is saved, or not.
    pub const Taken = struct {
        used: *Used,
        bytes: i64,

        pub fn done(t: Taken, io: Io, saved: bool) void {
            t.used.lock.lockUncancelable(io);
            defer t.used.lock.unlock(io);
            t.used.pending -= t.bytes;
            if (saved) t.used.size.? += t.bytes;
        }
    };

    pub fn init(gpa: std.mem.Allocator, mb: i64, full: []const u8) Limit {
        return .{ .most = mb << 20, .full = full, .each = .{ .gpa = gpa } };
    }

    /// Keeps bytes free for something that is about to be saved. measure finds out how much a team stores.
    pub fn take(l: *Limit, r: R, owner: m.Id, bytes: i64, context: anytype, comptime measure: fn (@TypeOf(context), R, m.Id) E!i64) E!?Taken {
        if (l.most == 0) return null;
        const u = try l.each.of(r.io, owner);
        u.lock.lockUncancelable(r.io);
        defer u.lock.unlock(r.io);
        const more = u.pending + bytes;
        if (u.size == null or u.size.? + more > l.most) {
            const start = Io.Clock.awake.now(r.io).nanoseconds;
            if (u.size != null and start < u.again) return l.refuse(r);
            u.size = try measure(context, r, owner);
            // A team without room left can ask again and again. That takes 5% of the time at most.
            const end = Io.Clock.awake.now(r.io).nanoseconds;
            u.again = end + 20 * (end - start);
            if (u.size.? + more > l.most) return l.refuse(r);
        }
        u.pending = more;
        return .{ .used = u, .bytes = bytes };
    }

    fn refuse(l: *const Limit, r: R) E {
        return r.fail(413, "{s}", .{l.full});
    }

    /// The same for a change to the database, inside its transaction. Should that fail after all, it counts
    /// until the next time everything is measured.
    pub fn add(l: *Limit, r: R, owner: m.Id, bytes: i64, context: anytype, comptime measure: fn (@TypeOf(context), R, m.Id) E!i64) E!void {
        if (try l.take(r, owner, bytes, context, measure)) |t| t.done(r.io, true);
    }
};

/// For what is only kept for a while: files in the trash, and events. A team is never refused anything over it.
/// When it becomes too much, the oldest goes earlier.
pub const Passing = struct {
    /// In bytes. 0 is no limit.
    most: i64,
    each: Each(Kept),

    const Kept = struct { lock: Io.Mutex = .init, size: ?i64 = null };

    pub fn init(gpa: std.mem.Allocator, mb: i64) Passing {
        return .{ .most = mb << 20, .each = .{ .gpa = gpa } };
    }

    /// For after something was added. When there is more than the most, trim removes the oldest until half of
    /// that is left, and returns what there is then.
    pub fn added(p: *Passing, r: R, owner: m.Id, bytes: i64, context: anytype, comptime trim: fn (@TypeOf(context), R, m.Id, i64) E!i64) E!void {
        if (p.most == 0) return;
        const k = try p.each.of(r.io, owner);
        k.lock.lockUncancelable(r.io);
        defer k.lock.unlock(r.io);
        if (k.size != null and k.size.? + bytes <= p.most) {
            k.size.? += bytes;
        } else k.size = try trim(context, r, owner, p.most);
    }
};

const Test = struct {
    there: i64 = 0,
    asked: usize = 0,

    fn measure(t: *Test, _: R, _: m.Id) E!i64 {
        t.asked += 1;
        return t.there;
    }

    fn trim(t: *Test, _: R, _: m.Id, most: i64) E!i64 {
        t.asked += 1;
        if (t.there > most) t.there = @divTrunc(most, 2);
        return t.there;
    }
};

test Limit {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var r: rules.Request = .{ .io = t.io, .a = arena.allocator() };
    var l: Limit = .init(arena.allocator(), 0, "full");
    const a, const b = .{ "0190a000-0000-7000-8000-000000000001", "0190a000-0000-7000-8000-000000000002" };
    var x: Test = .{ .there = 50 };
    try l.add(&r, a, 1 << 60, &x, Test.measure);
    l.most = 100;
    try l.add(&r, a, 30, &x, Test.measure);
    try l.add(&r, a, 20, &x, Test.measure);
    try t.expectEqual(1, x.asked);
    // More was taken than there is, so there is room after all.
    x.there = 60;
    const u = try l.each.of(t.io, a);
    u.again = 0;
    try l.add(&r, a, 40, &x, Test.measure);
    try t.expectEqual(2, x.asked);
    x.there = 100;
    u.again = 0;
    try t.expectError(error.Known, l.add(&r, a, 1, &x, Test.measure));
    try t.expectEqual(413, r.status);
    // Not measured again right away.
    u.again = std.math.maxInt(i96);
    try t.expectError(error.Known, l.add(&r, a, 1, &x, Test.measure));
    try t.expectEqual(3, x.asked);
    // What isn't saved in the end gives its room back.
    x.there = 90;
    const taken = (try l.take(&r, b, 10, &x, Test.measure)).?;
    try t.expectError(error.Known, l.add(&r, b, 1, &x, Test.measure));
    taken.done(t.io, false);
    try l.add(&r, b, 10, &x, Test.measure);
}

test Passing {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var r: rules.Request = .{ .io = t.io, .a = arena.allocator() };
    var p: Passing = .init(arena.allocator(), 0);
    p.most = 100;
    var x: Test = .{};
    for (0..100) |_| {
        x.there += 10;
        try p.added(&r, "0190a000-0000-7000-8000-000000000001", 10, &x, Test.trim);
        try t.expect(x.there <= 100);
    }
    try t.expect(x.asked <= 20);
}

test size {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_]struct { i64, []const u8 }{ .{ 1, "1 MB" }, .{ 1024, "1 GB" }, .{ 1500, "1500 MB" } }) |x| try std.testing.expectEqualStrings(x[1], try size(arena.allocator(), x[0]));
}
