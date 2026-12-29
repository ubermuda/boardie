//! Counts what visitors do, and says when it is too much.
const std = @import("std");
const Io = std.Io;
const rules = @import("rules.zig");

/// How often each visitor did something in the last minute, or another time. Like the Go server's library, it
/// counts in whole minutes, and takes the share of the minute before that still matters.
pub const Limit = struct {
    gpa: std.mem.Allocator,
    most: u32,
    /// How long that is for, in seconds.
    every: i64 = 60,
    /// When it started, so that not every server's minutes start at the same moment.
    start: i64 = 0,
    minute: i64 = 0,
    now: std.StringHashMapUnmanaged(u32) = .empty,
    before: std.StringHashMapUnmanaged(u32) = .empty,
    lock: Io.Mutex = .init,

    /// Counts one more, unless it is too much.
    pub fn allow(l: *Limit, r: *rules.Request, who: []const u8, comptime problem: []const u8) rules.Request.Error!void {
        const now = Io.Clock.real.now(r.io).toSeconds();
        l.lock.lockUncancelable(r.io);
        defer l.lock.unlock(r.io);
        if (try l.count(now, who, r.again) != null) return;
        try r.header("retry-after", try r.print("{d}", .{l.every}));
        return r.fail(429, problem, .{});
    }

    /// Counts one more, unless it is too much, and says in the answer how many are left.
    pub fn check(l: *Limit, r: *rules.Request, who: []const u8, comptime problem: []const u8) rules.Request.Error!void {
        const now = Io.Clock.real.now(r.io).toSeconds();
        const left = left: {
            l.lock.lockUncancelable(r.io);
            defer l.lock.unlock(r.io);
            break :left try l.count(now, who, r.again);
        };
        try r.header("x-ratelimit-limit", try r.print("{d}", .{l.most}));
        try r.header("x-ratelimit-reset", try r.print("{d}", .{now + l.every - @mod(now - l.start, l.every)}));
        try r.header("x-ratelimit-remaining", try r.print("{d}", .{left orelse 0}));
        if (left != null) return;
        try r.header("retry-after", try r.print("{d}", .{l.every}));
        return r.fail(429, problem, .{});
    }

    /// How many are left after this one, or null when it is too much. One that starts again was counted.
    fn count(l: *Limit, clock: i64, who: []const u8, again: bool) error{OutOfMemory}!?u64 {
        const seconds = clock - l.start;
        const minute = @divFloor(seconds, l.every);
        if (minute != l.minute) {
            std.mem.swap(std.StringHashMapUnmanaged(u32), &l.now, &l.before);
            l.forget(&l.now);
            if (minute != l.minute + 1) l.forget(&l.before);
            l.minute = minute;
        }
        const every: u64 = @intCast(l.every);
        const share = every - @as(u64, @intCast(@mod(seconds, l.every)));
        const had = ((l.before.get(who) orelse 0) * share + every / 2) / every + (l.now.get(who) orelse 0);
        if (again) return l.most -| had;
        if (had >= l.most) return null;
        if (l.now.getPtr(who)) |n| {
            n.* += 1;
        } else {
            const key = try l.gpa.dupe(u8, who);
            errdefer l.gpa.free(key);
            try l.now.put(l.gpa, key, 1);
        }
        return l.most - had - 1;
    }

    fn forget(l: *Limit, m: *std.StringHashMapUnmanaged(u32)) void {
        var it = m.keyIterator();
        while (it.next()) |k| l.gpa.free(k.*);
        m.clearAndFree(l.gpa);
    }
};

test "a limit" {
    var l: Limit = .{ .gpa = std.testing.allocator, .most = 10 };
    defer {
        l.forget(&l.now);
        l.forget(&l.before);
    }
    for (0..10) |_| try std.testing.expect(try l.count(600, "a", false) != null);
    try std.testing.expect(try l.count(601, "a", false) == null);
    try std.testing.expect(try l.count(601, "b", false) != null);
    for (0..20) |_| try std.testing.expectEqual(9, (try l.count(601, "b", true)).?);
    // Half of the minute before still counts.
    for (0..5) |_| try std.testing.expect(try l.count(690, "a", false) != null);
    try std.testing.expect(try l.count(690, "a", false) == null);
    try std.testing.expect(try l.count(900, "a", false) != null);
}
