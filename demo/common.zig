const std = @import("std");
pub const c = @import(".zig-cache/system.zig");
pub const Str = []const u8;
pub const A = std.mem.Allocator;
pub const gpa = std.heap.c_allocator;
pub const Buffer = std.ArrayList(u8);
pub const fmt = std.fmt.allocPrint;

pub fn eq(x: Str, y: Str) bool {
    return std.mem.eql(u8, x, y);
}
pub fn has(x: Str, y: Str) bool {
    return std.mem.find(u8, x, y) != null;
}
pub fn starts(x: Str, y: Str) bool {
    return std.mem.startsWith(u8, x, y);
}
pub fn before(x: Str, sep: u8) Str {
    return x[0 .. std.mem.findScalar(u8, x, sep) orelse x.len];
}
pub fn after(x: Str, sep: u8) Str {
    const i = std.mem.findScalar(u8, x, sep) orelse return "";
    return x[i + 1 ..];
}
pub fn trim(x: Str) Str {
    return std.mem.trim(u8, x, " \t\r\n");
}
pub fn any(x: Str, options: Str) bool {
    var it = std.mem.tokenizeScalar(u8, options, ' ');
    while (it.next()) |s| if (eq(s, x)) return true;
    return false;
}
pub fn env(name: [:0]const u8, fallback: [:0]const u8) [:0]const u8 {
    const v = c.getenv(name.ptr) orelse return fallback;
    return if (v[0] == 0) fallback else std.mem.span(v);
}
pub fn number(name: [:0]const u8, fallback: usize) usize {
    const n = std.fmt.parseInt(usize, env(name, ""), 10) catch return fallback;
    return if (n == 0) fallback else n;
}
pub fn json(a: A, v: anytype) !Str {
    return std.json.Stringify.valueAlloc(a, v, .{});
}
pub fn parse(a: A, comptime T: type, s: Str) !T {
    return std.json.parseFromSliceLeaky(T, a, s, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
}
pub fn now() i64 {
    return c.time(null);
}
pub fn millis() i64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return ts.sec * 1000 + @divTrunc(ts.nsec, 1_000_000);
}
pub fn random(out: []u8) void {
    if (c.getrandom(out.ptr, out.len, 0) != out.len) @panic("no random bytes");
}
pub fn hash(key: [16]u8, values: []const Str) u64 {
    var h = std.crypto.auth.siphash.SipHash64(2, 4).init(&key);
    for (values) |s| {
        h.update(s);
        h.update("\x00");
    }
    return h.finalInt();
}
pub fn read(a: A, path: [:0]const u8) !?Str {
    const f = c.fopen(path.ptr, "rb") orelse return if (c.__errno_location().* == c.ENOENT) null else error.Read;
    defer _ = c.fclose(f);
    if (c.fseek(f, 0, c.SEEK_END) != 0) return error.Read;
    const n = c.ftell(f);
    if (n < 0 or n > 32 << 20) return error.Read;
    c.rewind(f);
    const data = try a.alloc(u8, @intCast(n));
    if (c.fread(data.ptr, 1, data.len, f) != data.len) return error.Read;
    return data;
}
pub fn write(path: [:0]const u8, data: Str) !void {
    const tmp = try std.fmt.allocPrintSentinel(gpa, "{s}.new", .{path}, 0);
    defer gpa.free(tmp);
    const fd = c.open(tmp.ptr, c.O_WRONLY | c.O_CREAT | c.O_TRUNC | c.O_NOFOLLOW, @as(c_uint, 0o600));
    if (fd < 0) return error.Write;
    const n = c.write(fd, data.ptr, data.len);
    if (c.close(fd) != 0 or n != data.len or c.rename(tmp.ptr, path.ptr) != 0) return error.Write;
}

pub const Lock = struct {
    mutex: c.pthread_mutex_t = std.mem.zeroes(c.pthread_mutex_t),
    pub fn lock(self: *Lock) void {
        std.debug.assert(c.pthread_mutex_lock(&self.mutex) == 0);
    }
    pub fn unlock(self: *Lock) void {
        std.debug.assert(c.pthread_mutex_unlock(&self.mutex) == 0);
    }
};
