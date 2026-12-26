//! Counts what visitors do, and says when it is too much.
const std = @import("std");
const Io = std.Io;

/// How often each visitor did something in the last minute. Like the Go server's library, it
/// counts in whole minutes, and takes the share of the minute before that still matters.
pub const Limit = struct {
    gpa: std.mem.Allocator,
    most: u32,
    minute: i64 = 0,
    now: std.StringHashMapUnmanaged(u32) = .empty,
    before: std.StringHashMapUnmanaged(u32) = .empty,
    lock: Io.Mutex = .init,

    /// Counts one more, and says whether it fits.
    pub fn allows(l: *Limit, io: Io, who: []const u8) error{OutOfMemory}!bool {
        l.lock.lockUncancelable(io);
        defer l.lock.unlock(io);
        return l.count(Io.Clock.awake.now(io).toSeconds(), who);
    }

    fn count(l: *Limit, seconds: i64, who: []const u8) error{OutOfMemory}!bool {
        const minute = @divFloor(seconds, 60);
        if (minute != l.minute) {
            std.mem.swap(std.StringHashMapUnmanaged(u32), &l.now, &l.before);
            l.forget(&l.now);
            if (minute != l.minute + 1) l.forget(&l.before);
            l.minute = minute;
        }
        const left: u64 = @intCast(60 - @mod(seconds, 60));
        const had = (l.before.get(who) orelse 0) * left / 60 + (l.now.get(who) orelse 0);
        if (had >= l.most) return false;
        if (l.now.getPtr(who)) |n| {
            n.* += 1;
        } else {
            const key = try l.gpa.dupe(u8, who);
            errdefer l.gpa.free(key);
            try l.now.put(l.gpa, key, 1);
        }
        return true;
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
    for (0..10) |_| try std.testing.expect(try l.count(600, "a"));
    try std.testing.expect(!try l.count(601, "a"));
    try std.testing.expect(try l.count(601, "b"));
    // Half of the minute before still counts.
    for (0..5) |_| try std.testing.expect(try l.count(690, "a"));
    try std.testing.expect(!try l.count(690, "a"));
    try std.testing.expect(try l.count(900, "a"));
}
