//! Reads from a connection, but doesn't wait for ever. Without a limit, a few hundred visitors who
//! send nothing could keep everyone else out.
const std = @import("std");
const Io = std.Io;

pub const Patient = struct {
    inner: Io.net.Stream.Reader,
    real: *const Io.Reader.VTable,
    until: ?Io.Clock.Timestamp = null,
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

    /// How long everything that is read from now on may take together.
    pub fn allow(p: *Patient, seconds: ?i64) void {
        p.until = if (seconds) |s| Io.Clock.Timestamp.now(p.inner.io, .awake).addDuration(.{ .raw = .fromSeconds(s), .clock = .awake }) else null;
    }

    fn wait(r: *Io.Reader) Io.Reader.Error!void {
        const inner: *Io.net.Stream.Reader = @alignCast(@fieldParentPtr("interface", r));
        const p: *Patient = @alignCast(@fieldParentPtr("inner", inner));
        // Negative when there is time. Somebody who may take as long as they need still can't stop.
        const left = if (p.until) |until| until.untilNow(p.inner.io).raw.toMilliseconds() else -60_000;
        if (left >= 0) return error.ReadFailed;
        var polls = [_]std.posix.pollfd{.{ .fd = p.inner.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        if ((std.posix.poll(&polls, @intCast(-left)) catch return error.ReadFailed) == 0) return error.ReadFailed;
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
        return p.real.readVec(r, to);
    }
};
