//! Passes events on to whoever follows them.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;

/// What decides who gets an event.
pub const About = struct {
    /// Whose event it is. Each owner has their own numbers.
    owner: []const u8,
    seq: i64,
    /// What happened, such as card.moved. Empty when another server saved it.
    type: []const u8 = "",
    /// Empty when it isn't about one.
    board: []const u8 = "",
    /// Who it is for, when that isn't everyone on its board, or everyone.
    to: []const []const u8 = &.{},
    /// Whether it says what a person has seen, which their agents don't need.
    seen: bool = false,
    /// The people who may see another board from then on, or one less.
    moved: []const []const u8 = &.{},
    /// The last thing somebody hears about a board.
    removed: bool = false,

    /// Of an event, or of a part of one.
    pub fn of(a: std.mem.Allocator, owner: []const u8, e: anytype) std.mem.Allocator.Error!About {
        const eql = std.mem.eql;
        const removed = eql(u8, e.type, "board.removed");
        var moved: std.ArrayList([]const u8) = .empty;
        if (removed) {
            try moved.appendSlice(a, e.to orelse &.{});
        } else if (eql(u8, e.type, "board.created")) {
            if (e.actor.personId) |id| try moved.append(a, id);
        } else if (eql(u8, e.type, "board.shared")) {
            for (e.changes) |c| if (eql(u8, c.kind, "member")) try moved.append(a, c.id);
        }
        return .{
            .owner = owner,
            .seq = e.seq,
            .type = e.type,
            .board = e.boardId orelse "",
            .to = e.to orelse &.{},
            .seen = e.seen != null,
            .moved = moved.items,
            .removed = removed,
        };
    }
};

/// An event as it was saved. Shared by all who read it.
pub const Said = struct {
    about: About,
    /// Empty when another server saved it, and it has to be read from the database.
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
        own.owner = try a.dupe(u8, about.owner);
        own.type = try a.dupe(u8, about.type);
        own.board = try a.dupe(u8, about.board);
        own.to = try all(a, about.to);
        own.moved = try all(a, about.moved);
        s.* = .{ .about = own, .payload = try a.dupe(u8, payload), .arena = undefined };
        s.arena = arena.state;
        return s;
    }

    fn all(a: std.mem.Allocator, ids: []const []const u8) ![]const []const u8 {
        const own = try a.alloc([]const u8, ids.len);
        for (ids, own) |x, *o| o.* = try a.dupe(u8, x);
        return own;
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
    /// Hears of every event too, of all owners, and of nothing when there may be some that aren't known. It
    /// can't take long.
    also: ?struct { of: *anyopaque, hear: *const fn (*anyopaque, ?About) void } = null,

    pub fn init(gpa: std.mem.Allocator) !Hub {
        const bell = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(bell) != .SUCCESS) return error.SystemResources;
        return .{ .gpa = gpa, .bell = @intCast(bell) };
    }

    pub fn ring(h: *Hub) void {
        if (@import("builtin").os.tag != .linux or h.bell < 0) return; // No live connections in the admin program.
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
        if (h.also) |x| x.hear(x.of, s.about);
        const slot = &h.ring_of[h.count % room];
        h.count += 1;
        if (slot.*) |old| old.drop(h.gpa);
        slot.* = null;
        if (h.followers == 0) return s.drop(h.gpa);
        slot.* = s;
        h.ring();
    }

    /// Says that somebody follows, so that what is new is kept. There may be only so many. Returns how
    /// often access may have ended until now.
    pub fn join(h: *Hub, io: Io, most: usize) ?u64 {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        if (h.followers >= most) return null;
        h.followers += 1;
        return h.checks;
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

    /// Says that there may be something new in the database.
    pub fn look(h: *Hub, io: Io) void {
        h.lock.lockUncancelable(io);
        defer h.lock.unlock(io);
        h.gaps += 1;
        if (h.also) |x| x.hear(x.of, null);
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
