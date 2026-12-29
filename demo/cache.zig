//! Up to four requests can fill answers concurrently. Every sender retains a
//! reference until the last byte has gone, even after an invalidation.
const std = @import("std");
const u = @import("common.zig");
const c = u.c;
const http = @import("http.zig");
const guests = @import("guests.zig");
const A = u.A;
const Str = u.Str;
const gpa = u.gpa;
pub const gzip = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
pub const large = 12 << 20;

pub fn compressed(a: A, text: Str, level: c_int) !Str {
    var stream: c.z_stream = .{};
    if (c.deflateInit2_(&stream, level, c.Z_DEFLATED, -15, 8, c.Z_DEFAULT_STRATEGY, c.zlibVersion(), @sizeOf(c.z_stream)) != c.Z_OK) return error.Compress;
    defer _ = c.deflateEnd(&stream);
    const out = try a.alloc(u8, c.deflateBound(&stream, text.len) + 16);
    stream.next_in = @constCast(text.ptr);
    stream.avail_in = @intCast(text.len);
    stream.next_out = out.ptr;
    stream.avail_out = @intCast(out.len);
    if (c.deflate(&stream, c.Z_SYNC_FLUSH) != c.Z_OK or stream.avail_in != 0 or stream.avail_out == 0) return error.Compress;
    return out[0..stream.total_out];
}
const Part = struct { plain: Str, small: Str, slot: u8 };
pub fn split(a: A, text: Str) ![]Part {
    var rest = text;
    var parts: std.ArrayList(Part) = .empty;
    while (true) {
        const plain = u.before(rest, 0);
        const end = rest.len == plain.len;
        if (!end and rest.len - plain.len < 2) return error.Slot;
        const slot = if (end) 0 else rest[plain.len + 1];
        try parts.append(a, .{ .plain = plain, .small = try compressed(a, plain, c.Z_DEFAULT_COMPRESSION), .slot = slot });
        if (end) return parts.items;
        rest = rest[plain.len + 2 ..];
    }
}
pub const Pieces = std.ArrayList(Str);
pub fn personalize(a: A, parts: []const Part, g: *const guests.Guest, zip: bool) ![]Str {
    var out: Pieces = .empty;
    var crc = std.hash.Crc32.init();
    var total: usize = 0;
    if (zip) try out.append(a, gzip);
    for (parts) |p| {
        try out.append(a, if (zip) p.small else p.plain);
        const value: Str = switch (p.slot) {
            'm' => g.me,
            'n' => g.name,
            else => "",
        };
        if (zip) {
            crc.update(p.plain);
            crc.update(value);
            total += p.plain.len + value.len;
            if (value.len > 65535) return error.TooLarge;
            if (value.len != 0) {
                const prefix = try a.alloc(u8, 5);
                prefix[0] = 0;
                std.mem.writeInt(u16, prefix[1..3], @intCast(value.len), .little);
                std.mem.writeInt(u16, prefix[3..5], ~@as(u16, @intCast(value.len)), .little);
                try out.append(a, prefix);
            }
        }
        if (value.len != 0) try out.append(a, value);
    }
    if (zip) {
        const footer = try a.alloc(u8, 13);
        @memcpy(footer[0..5], "\x01\x00\x00\xff\xff");
        std.mem.writeInt(u32, footer[5..9], crc.final(), .little);
        std.mem.writeInt(u32, footer[9..13], @intCast(total), .little);
        try out.append(a, footer);
    }
    return out.items;
}

pub const Answer = struct {
    memory: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(gpa),
    response: http.Response = .{},
    pieces: []const Part = &.{},
    file: bool = false,
    since: i64 = 0,
    size: usize = 0,
    users: usize = 1,

    fn release(ans: *Answer, cache: *Cache) void {
        ans.users -= 1;
        if (ans.users == 0) {
            cache.held -= ans.size;
            ans.memory.deinit();
            gpa.destroy(ans);
        }
    }
    pub fn conditional(ans: *const Answer, has: Str) http.Response {
        const tag = http.header(ans.response.headers, "ETag");
        if (ans.response.status == 200 and tag.len != 0 and u.has(has, std.mem.cutPrefix(u8, tag, "W/") orelse tag)) return .{ .status = 304, .headers = ans.response.headers };
        return ans.response;
    }
};
pub const Cache = struct {
    mutex: u.Lock = .{},
    lanes: [4]u.Lock = @splat(.{}),
    answers: std.array_hash_map.String(*Answer) = .empty,
    generation: usize = 0,
    held: usize = 0,
    pub fn changed(self: *Cache) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.forget();
    }
    fn forget(self: *Cache) void {
        self.generation += 1;
        var i = self.answers.count();
        while (i > 0) {
            i -= 1;
            const ans = self.answers.values()[i];
            if (!ans.file) {
                self.answers.swapRemoveAt(i);
                ans.release(self);
            }
        }
    }
    pub fn room(self: *Cache, ans: *Answer, bytes: usize) !void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const limit: usize = if (ans.size + bytes > 256 << 10) large else 24 << 20;
        if (self.held + bytes > limit) self.forget();
        if (self.held + bytes > limit) return error.Full;
        ans.size += bytes;
        self.held += bytes;
    }
    pub fn done(self: *Cache, ans: *Answer) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        ans.release(self);
    }
    pub fn get(self: *Cache, key: Str, file: bool, fill: anytype) !*Answer {
        const lane = &self.lanes[std.hash.Wyhash.hash(0, key) % 4];
        lane.lock();
        defer lane.unlock();
        self.mutex.lock();
        const generation = self.generation;
        if (self.answers.get(key)) |ans| {
            if (ans.file or u.millis() - ans.since < 60000) {
                ans.users += 1;
                self.mutex.unlock();
                return ans;
            }
            _ = self.answers.swapRemove(key);
            ans.release(self);
        }
        self.mutex.unlock();
        const ans = try gpa.create(Answer);
        ans.* = .{ .file = file, .since = u.millis() };
        errdefer self.done(ans);
        try self.room(ans, key.len + 1000);
        try fill.load(self, ans);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (ans.response.status == 200 and (generation == self.generation or file)) {
            try self.answers.put(gpa, try ans.memory.allocator().dupe(u8, key), ans);
            ans.users += 1;
        }
        return ans;
    }
};
pub const Loader = struct {
    req: http.Ask,
    personal: bool,
    page: bool,
    host: Str,
    everybody: Str,
    pub fn load(l: Loader, cache: *Cache, ans: *Answer) !void {
        const a = ans.memory.allocator();
        var input: http.Input = undefined;
        const upstream = try l.req.open(a, &input);
        defer http.close(input.fd);
        var body: u.Buffer = .empty;
        if (input.left) |n| {
            if (n > large) return error.Full;
            try cache.room(ans, n);
            try body.ensureTotalCapacityPrecise(a, n);
        }
        while (true) {
            const part = try input.piece();
            if (part.len == 0) break;
            if (body.items.len + part.len > body.capacity) {
                const more = @max(4096, body.capacity, part.len);
                try cache.room(ans, more);
                try body.ensureTotalCapacityPrecise(a, body.capacity + more);
            }
            body.appendSliceAssumeCapacity(part);
            try input.finishPiece();
        }
        const headers = try http.safeHeaders(a, upstream.headers, l.personal);
        ans.response = .{ .status = upstream.status, .headers = headers, .body = body.items };
        if (l.personal) {
            const marked = if (upstream.status == 200 and (!l.page or u.starts(http.header(headers, "Content-Type"), "text/html"))) try guests.mark(a, body.items, l.everybody, l.page, l.host) else body.items;
            ans.pieces = try split(a, marked);
            ans.response.body = marked;
        }
        const actual = ans.memory.queryCapacity();
        if (actual > ans.size) try cache.room(ans, actual - ans.size);
    }
};
