//! The memory of one request. Small things come from an arena. Large ones are on their own, because an
//! arena takes half as much again for each, and can't give back what a text that grows leaves behind.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const Room = @This();

arena: std.heap.ArenaAllocator,
first: ?*Large = null,

const large = 64 << 10;
const before = std.mem.alignForward(usize, @sizeOf(Large), 16);

/// What is in front of something large.
const Large = struct {
    before: ?*Large,
    after: ?*Large,
    /// With this in front of it.
    size: usize,

    fn memory(l: *Large) []align(16) u8 {
        return @as([*]align(16) u8, @ptrCast(@alignCast(l)))[0..l.size];
    }
};

pub fn init(gpa: Allocator) Room {
    return .{ .arena = .init(gpa) };
}

pub fn deinit(room: *Room) void {
    room.clear();
    room.arena.deinit();
}

/// Gives back everything, except a little for the next request.
pub fn reset(room: *Room) void {
    room.clear();
    _ = room.arena.reset(.{ .retain_with_limit = 128 << 10 });
}

fn clear(room: *Room) void {
    while (room.first) |l| {
        room.first = l.after;
        room.arena.child_allocator.free(l.memory());
    }
}

/// Only for one thread at a time.
pub fn allocator(room: *Room) Allocator {
    return .{ .ptr = room, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
}

fn isLarge(len: usize, alignment: Alignment) bool {
    return len >= large and alignment.toByteUnits() <= 16;
}

fn link(room: *Room, l: *Large) void {
    if (l.before) |x| x.after = l else room.first = l;
    if (l.after) |x| x.before = l;
}

fn alloc(ptr: *anyopaque, len: usize, alignment: Alignment, at: usize) ?[*]u8 {
    const room: *Room = @ptrCast(@alignCast(ptr));
    if (!isLarge(len, alignment)) return room.arena.allocator().rawAlloc(len, alignment, at);
    const size = std.math.add(usize, len, before) catch return null;
    const p = room.arena.child_allocator.rawAlloc(size, .@"16", at) orelse return null;
    const l: *Large = @ptrCast(@alignCast(p));
    l.* = .{ .before = null, .after = room.first, .size = size };
    room.link(l);
    return p + before;
}

fn resize(ptr: *anyopaque, memory: []u8, alignment: Alignment, len: usize, at: usize) bool {
    const room: *Room = @ptrCast(@alignCast(ptr));
    const is = isLarge(memory.len, alignment);
    if (is != isLarge(len, alignment)) return false;
    if (!is) return room.arena.allocator().rawResize(memory, alignment, len, at);
    const l: *Large = @ptrCast(@alignCast(memory.ptr - before));
    const size = std.math.add(usize, len, before) catch return false;
    if (!room.arena.child_allocator.rawResize(l.memory(), .@"16", size, at)) return false;
    l.size = size;
    return true;
}

fn remap(ptr: *anyopaque, memory: []u8, alignment: Alignment, len: usize, at: usize) ?[*]u8 {
    const room: *Room = @ptrCast(@alignCast(ptr));
    const is = isLarge(memory.len, alignment);
    if (is != isLarge(len, alignment)) return null;
    if (!is) return room.arena.allocator().rawRemap(memory, alignment, len, at);
    const old: *Large = @ptrCast(@alignCast(memory.ptr - before));
    const size = std.math.add(usize, len, before) catch return null;
    const p = room.arena.child_allocator.rawRemap(old.memory(), .@"16", size, at) orelse return null;
    const l: *Large = @ptrCast(@alignCast(p));
    l.size = size;
    room.link(l);
    return p + before;
}

fn free(ptr: *anyopaque, memory: []u8, alignment: Alignment, at: usize) void {
    const room: *Room = @ptrCast(@alignCast(ptr));
    if (!isLarge(memory.len, alignment)) return room.arena.allocator().rawFree(memory, alignment, at);
    const l: *Large = @ptrCast(@alignCast(memory.ptr - before));
    if (l.before) |x| x.after = l.after else room.first = l.after;
    if (l.after) |x| x.before = l.before;
    room.arena.child_allocator.rawFree(l.memory(), .@"16", at);
}

test Room {
    const t = std.testing;
    var room: Room = .init(t.allocator);
    defer room.deinit();
    const a = room.allocator();
    for (0..3) |_| {
        var lists: [5]std.ArrayList(u8) = @splat(.empty);
        // They grow past what is large in turn, and one is freed from the middle.
        for (0..40_000) |i| for (&lists, 0..) |*l, n| try l.appendSlice(a, &.{ @truncate(i), @intCast(n), 1, 2, 3 });
        lists[2].clearAndFree(a);
        lists[3].shrinkAndFree(a, 100_000);
        lists[4].shrinkAndFree(a, 10);
        for (&lists, 0..) |l, n| for (l.items, 0..) |b, i| {
            const want: u8 = switch (i % 5) {
                0 => @truncate(i / 5),
                1 => @intCast(n),
                else => |k| @intCast(k - 1),
            };
            try t.expectEqual(want, b);
        };
        const one = try a.alignedAlloc(u8, .@"64", 100_000);
        one[99_999] = 1;
        room.reset();
        try t.expect(room.first == null);
    }
}
