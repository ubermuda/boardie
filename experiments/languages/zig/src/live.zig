//! Passes events on to whoever follows them.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;

/// What decides who gets an event.
pub const About = struct {
    seq: i64,
    /// Empty when it isn't about one.
    board: []const u8,
    /// Who it is for, when that isn't everyone on its board, or everyone.
    to: []const []const u8,
    /// Whether it says what a person has seen, which their agents don't need.
    seen: bool,
    /// Whether somebody may now see another board, or one less.
    boards: bool,
    /// The last thing somebody hears about a board.
    removed: bool,

    /// Of an event, or of a part of one.
    pub fn of(e: anytype) About {
        const eql = std.mem.eql;
        const removed = eql(u8, e.type, "board.removed");
        return .{
            .seq = e.seq,
            .board = e.boardId orelse "",
            .to = e.to orelse &.{},
            .seen = e.seen != null,
            .boards = removed or eql(u8, e.type, "board.shared") or eql(u8, e.type, "board.created"),
            .removed = removed,
        };
    }
};

/// An event as it was saved. Shared by all who read it.
pub const Said = struct {
    about: About,
    payload: []const u8,
    users: std.atomic.Value(u32) = .init(1),
    /// Holds all of it.
    arena: std.heap.ArenaAllocator.State,

    pub fn make(gpa: std.mem.Allocator, about: About, payload: []const u8) !*Said {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const s = try a.create(Said);
        var own = about;
        own.board = try a.dupe(u8, about.board);
        const to = try a.alloc([]const u8, about.to.len);
        for (about.to, to) |x, *o| o.* = try a.dupe(u8, x);
        own.to = to;
        s.* = .{ .about = own, .payload = try a.dupe(u8, payload), .arena = undefined };
        s.arena = arena.state;
        return s;
    }

    pub fn drop(s: *Said, gpa: std.mem.Allocator) void {
        if (s.users.fetchSub(1, .acq_rel) != 1) return;
        s.arena.promote(gpa).deinit();
    }
};

pub const Hub = struct {
    /// Readers that fall further behind than this read the database again.
    const room = 256;

    gpa: std.mem.Allocator,
    ring_of: [room]?*Said = @splat(null),
    /// How many have been told.
    count: u64 = 0,
    followers: usize = 0,
    /// How often access may have ended for somebody.
    checks: u64 = 0,
    /// How often there was something new that isn't in the ring.
    gaps: u64 = 0,
    lock: Io.Mutex = .init,
    /// Rings when there is something to hear.
    bell: i32,

    pub fn init(gpa: std.mem.Allocator) !Hub {
        const bell = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(bell) != .SUCCESS) return error.SystemResources;
        return .{ .gpa = gpa, .bell = @intCast(bell) };
    }

    pub fn ring(h: *Hub) void {
        const one: u64 = 1;
        _ = linux.write(h.bell, std.mem.asBytes(&one), 8);
    }

    /// Makes the bell ring again for what comes after this.
    pub fn silence(h: *Hub) void {
        var n: u64 = 0;
        _ = linux.read(h.bell, std.mem.asBytes(&n), 8);
    }

    /// Takes over the event.
    pub fn tell(h: *Hub, io: Io, s: *Said) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        const slot = &h.ring_of[h.count % room];
        h.count += 1;
        if (slot.*) |old| old.drop(h.gpa);
        slot.* = null;
        if (h.followers == 0) return s.drop(h.gpa);
        slot.* = s;
        h.ring();
    }

    /// Says that somebody follows, so that what is new is kept. There may be only so many.
    pub fn join(h: *Hub, io: Io, most: usize) ?Follower {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        if (h.followers >= most) return null;
        h.followers += 1;
        return .{ .hub = h, .next = h.count, .checks = h.checks, .gaps = h.gaps };
    }

    pub fn leave(h: *Hub, io: Io) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.followers -= 1;
    }

    pub fn listen(h: *Hub, io: Io) Follower {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        return .{ .hub = h, .next = h.count, .checks = h.checks, .gaps = h.gaps };
    }

    /// Makes everyone who follows check that they still may.
    pub fn recheck(h: *Hub, io: Io) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.checks += 1;
        h.ring();
    }

    /// Makes everyone who follows look in the database, because another server saved something.
    pub fn look(h: *Hub, io: Io) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.gaps += 1;
        h.ring();
    }
};

pub const Follower = struct {
    hub: *Hub,
    next: u64,
    checks: u64,
    gaps: u64,

    pub const Heard = union(enum) { said: *Said, behind, check };

    /// What is new, if there is something.
    pub fn hear(f: *Follower, io: Io) ?Heard {
        const h = f.hub;
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        if (f.checks != h.checks) {
            f.checks = h.checks;
            return .check;
        }
        if (f.gaps != h.gaps or h.count - f.next > Hub.room) {
            f.gaps = h.gaps;
            f.next = h.count;
            return .behind;
        }
        if (f.next == h.count) return null;
        defer f.next += 1;
        const s = h.ring_of[f.next % Hub.room] orelse return .behind;
        _ = s.users.fetchAdd(1, .monotonic);
        return .{ .said = s };
    }
};
