//! Reads from a connection, but doesn't wait for ever. Without a limit, a few hundred visitors who
//! send nothing could keep everyone else out.
const std = @import("std");
const Io = std.Io;

pub const Patient = struct {
    inner: Io.net.Stream.Reader,
    real: *const Io.Reader.VTable,
    /// When everything has to be there, in ms. For a file it depends on how much has come.
    until: i64 = 0,
    file: ?struct { since: i64, got: u64 = 0 } = null,
    /// Whether it took too long.
    late: bool = false,
    /// Whether anything was read.
    used: bool = false,

    pub fn init(p: *Patient, stream: Io.net.Stream, io: Io, buffer: []u8) void {
        p.* = .{ .inner = stream.reader(io, buffer), .real = undefined };
        p.real = p.inner.interface.vtable;
        p.inner.interface.vtable = &.{ .stream = pass, .readVec = readVec };
    }

    pub fn reader(p: *Patient) *Io.Reader {
        return &p.inner.interface;
    }

    fn now(p: *const Patient) i64 {
        return Io.Clock.awake.now(p.inner.io).toMilliseconds();
    }

    /// How long everything that is read from now on may take together.
    pub fn allow(p: *Patient, seconds: i64) void {
        p.until = p.now() + seconds * 1000;
        p.file = null;
    }

    /// A file may take as long as it needs, but it has to go on. Otherwise one that stopped halfway would
    /// keep its connection, and its place on the disk, without an end.
    pub fn allowFile(p: *Patient) void {
        p.file = .{ .since = p.now() };
    }

    /// How long to wait for more of a file, in ms: 30 seconds, and after a minute it needs 1 KB a second
    /// on average.
    fn patience(passed: i64, got: u64) i64 {
        return @min(30_000, 60_000 + @as(i64, @intCast(got / 1024)) * 1000 - passed);
    }

    fn wait(r: *Io.Reader) Io.Reader.Error!void {
        const inner: *Io.net.Stream.Reader = @alignCast(@fieldParentPtr("interface", r));
        const p: *Patient = @alignCast(@fieldParentPtr("inner", inner));
        const left = if (p.file) |f| patience(p.now() - f.since, f.got) else p.until - p.now();
        p.late = left <= 0;
        if (p.late) return error.ReadFailed;
        var polls = [_]std.posix.pollfd{.{ .fd = p.inner.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        if ((std.posix.poll(&polls, @intCast(left)) catch return error.ReadFailed) == 0) {
            p.late = true;
            return error.ReadFailed;
        }
    }

    fn pass(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        var to: [1][]u8 = .{limit.slice(try w.writableSliceGreedy(1))};
        const n = try readVec(r, &to);
        w.advance(n);
        return n;
    }

    fn readVec(r: *Io.Reader, to: [][]u8) Io.Reader.Error!usize {
        try wait(r);
        const inner: *Io.net.Stream.Reader = @alignCast(@fieldParentPtr("interface", r));
        const p: *Patient = @alignCast(@fieldParentPtr("inner", inner));
        p.used = true;
        const before = r.bufferedLen();
        const n = try p.real.readVec(r, to);
        // The rest of what came is in the buffer.
        if (p.file) |*f| f.got += n + r.bufferedLen() - before;
        return n;
    }
};

test "a file has to go on" {
    const t = std.testing;
    try t.expectEqual(30_000, Patient.patience(0, 0));
    try t.expectEqual(10_000, Patient.patience(50_000, 0));
    try t.expectEqual(30_000, Patient.patience(3_600_000, 4 << 20));
    try t.expect(Patient.patience(3_600_000, 1 << 20) <= 0);
}
