//! Passes events on to whoever follows them.
const std = @import("std");
const Io = std.Io;

/// An event as it was saved, and what decides who gets it. Shared by all who read it.
pub const Said = struct {
    seq: i64,
    board: []const u8,
    /// Whether it is about agents or about what a person has seen, which agents don't get.
    hidden: bool,
    payload: []const u8,
    users: std.atomic.Value(u32) = .init(1),

    pub fn make(gpa: std.mem.Allocator, seq: i64, board: []const u8, hidden: bool, payload: []const u8) !*Said {
        const s = try gpa.create(Said);
        errdefer gpa.destroy(s);
        const text = try std.mem.concat(gpa, u8, &.{ board, payload });
        s.* = .{ .seq = seq, .board = text[0..board.len], .hidden = hidden, .payload = text[board.len..] };
        return s;
    }

    pub fn drop(s: *Said, gpa: std.mem.Allocator) void {
        if (s.users.fetchSub(1, .acq_rel) != 1) return;
        gpa.free(s.board.ptr[0 .. s.board.len + s.payload.len]);
        gpa.destroy(s);
    }
};

pub const Hub = struct {
    /// Readers that fall further behind than this read the database again.
    const room = 256;

    gpa: std.mem.Allocator,
    ring: [room]?*Said = @splat(null),
    /// How many have been told.
    count: u64 = 0,
    followers: usize = 0,
    /// How often access may have ended for somebody.
    checks: u64 = 0,
    /// How often there was something new that isn't in the ring.
    gaps: u64 = 0,
    lock: Io.Mutex = .init,
    news: Io.Condition = .init,

    /// Takes over the event.
    pub fn tell(h: *Hub, io: Io, s: *Said) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        const slot = &h.ring[h.count % room];
        h.count += 1;
        if (slot.*) |old| old.drop(h.gpa);
        slot.* = null;
        if (h.followers == 0) return s.drop(h.gpa);
        slot.* = s;
        h.news.broadcast(io);
    }

    pub fn follow(h: *Hub, io: Io) Follower {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.followers += 1;
        return .{ .hub = h, .next = h.count, .checks = h.checks, .gaps = h.gaps };
    }

    /// Makes everyone who follows check that they still may.
    pub fn recheck(h: *Hub, io: Io) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.checks += 1;
        h.news.broadcast(io);
    }

    /// Makes everyone who follows look in the database, because another server saved something.
    pub fn look(h: *Hub, io: Io) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.gaps += 1;
        h.news.broadcast(io);
    }
};

pub const Follower = struct {
    hub: *Hub,
    next: u64,
    checks: u64,
    gaps: u64,

    fn quiet(f: *const Follower) bool {
        return f.next == f.hub.count and f.checks == f.hub.checks and f.gaps == f.hub.gaps;
    }

    pub const Heard = union(enum) { said: *Said, behind, nothing, check };

    /// Waits for the next event until a moment.
    pub fn hear(f: *Follower, io: Io, until: Io.Clock.Timestamp) Heard {
        const h = f.hub;
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        while (f.quiet()) h.news.waitTimeout(io, &h.lock, .{ .deadline = until }) catch {
            if (f.quiet()) return .nothing;
        };
        if (f.checks != h.checks) {
            f.checks = h.checks;
            return .check;
        }
        if (f.gaps != h.gaps or h.count - f.next > Hub.room) {
            f.gaps = h.gaps;
            f.next = h.count;
            return .behind;
        }
        defer f.next += 1;
        const s = h.ring[f.next % Hub.room] orelse return .behind;
        _ = s.users.fetchAdd(1, .monotonic);
        return .{ .said = s };
    }

    pub fn leave(f: *Follower, io: Io) void {
        f.hub.lock.lockUncancelable(io);
        defer f.hub.lock.unlock(io);
        f.hub.followers -= 1;
    }
};
