//! Reads the sessions that the Go server kept, so that nobody has to sign in again after the change to this one.
//! They are in Go's own format, gob: https://pkg.go.dev/encoding/gob. It comes in messages. The first ones
//! describe the types, and the last one has the time when it ends, which is also next to it in the database, and
//! a map with the values.
const std = @import("std");
const eql = std.mem.eql;

pub const Error = error{NotGob};

pub const Session = struct {
    person: []const u8 = "",
    round: i64 = 0,
    browser: []const u8 = "",
};

/// The texts are parts of what is given.
pub fn session(bytes: []const u8) Error!Session {
    var all: Reader = .{ .rest = bytes };
    while (true) {
        var x: Reader = .{ .rest = try all.text() };
        // Descriptions of types have a negative number.
        if (try x.signed() < 0) continue;
        if (all.rest.len > 0) return error.NotGob;
        return values(&x);
    }
}

fn values(x: *Reader) Error!Session {
    // Each field starts with how many further it is than the one before, and those without a value are left out.
    var field = try x.number();
    if (field == 1) {
        _ = try x.text(); // when it ends
        field += try x.number();
    }
    var s: Session = .{};
    if (field == 2) {
        for (0..try x.number()) |_| {
            const name = try x.text();
            const kind = try x.text();
            _ = try x.signed();
            var v: Reader = .{ .rest = try x.text() };
            if (try v.number() != 0) return error.NotGob;
            if (eql(u8, kind, "string")) {
                const text = try v.text();
                // This is its name from when there was only the owner.
                if (eql(u8, name, "owner")) s.person = text;
                if (eql(u8, name, "browser")) s.browser = text;
            } else if (eql(u8, kind, "int") and eql(u8, name, "round")) s.round = try v.signed();
        }
        if (try x.number() != 0) return error.NotGob;
    } else if (field != 1) return error.NotGob;
    return if (x.rest.len == 0) s else error.NotGob;
}

const Reader = struct {
    rest: []const u8,

    fn take(x: *Reader, n: u64) Error![]const u8 {
        if (n > x.rest.len) return error.NotGob;
        defer x.rest = x.rest[@intCast(n)..];
        return x.rest[0..@intCast(n)];
    }

    /// A small one is in one byte. Before others is how many bytes they have, as a negative number.
    fn number(x: *Reader) Error!u64 {
        const first = (try x.take(1))[0];
        if (first < 0x80) return first;
        const n = @as(u16, 0x100) - first;
        if (n > 8) return error.NotGob;
        var v: u64 = 0;
        for (try x.take(n)) |b| v = v << 8 | b;
        return v;
    }

    /// The lowest bit says whether the others are turned around.
    fn signed(x: *Reader) Error!i64 {
        const v = try x.number();
        const half: i64 = @intCast(v >> 1);
        return if (v & 1 == 1) ~half else half;
    }

    fn text(x: *Reader) Error![]const u8 {
        return x.take(try x.number());
    }
};

test session {
    const t = std.testing;
    // What the Go server wrote.
    const types = "257f030102ff800001020108446561646c696e6501ff8200010656616c75657301ff8400000010ff810501010454696d6501ff8200000027ff83040101176d61705b737472696e675d696e74657266616365207b7d01ff8400010c0110";
    const person = "0190a000-0000-7000-8000-000000000001";
    var b: [512]u8 = undefined;
    const whole = struct {
        fn whole(to: []u8, comptime hex: []const u8) []const u8 {
            return std.fmt.hexToBytes(to, types ++ hex) catch unreachable;
        }
    }.whole;
    const signed_in = "00006fff80010f010000000ee2ca602500000006ffff0103056f776e657206737472696e670c26002430313930613030302d303030302d373030302d383030302d30303030303030303030303105726f756e6403696e74040200060762726f7773657206737472696e670c05000361626300";
    try t.expectEqualDeep(Session{ .person = person, .round = 3, .browser = "abc" }, try session(whole(&b, signed_in)));
    try t.expectEqualDeep(Session{ .browser = "abc" }, try session(whole(&b, "000056ff80010f010000000ee2ca602500000006ffff0103096f6964632e6c696e6b04626f6f6c020200010a6f6964632e737461746506737472696e670c030001780762726f7773657206737472696e670c05000361626300")));
    try t.expectEqualDeep(Session{ .person = person, .round = -70000 }, try session(whole(&b, "00005cff80010f010000000ee2ca602500000006ffff0102056f776e657206737472696e670c26002430313930613030302d303030302d373030302d383030302d30303030303030303030303105726f756e6403696e74040500fd0222df00")));
    try t.expectEqualDeep(Session{}, try session(whole(&b, "000016ff80010f010000000ee2ca602500000006ffff010000")));
    // Nothing that is cut off or changed may do more than fail.
    const good = whole(&b, signed_in);
    for (0..good.len) |n| try t.expectError(error.NotGob, session(good[0..n]));
    var random: std.Random.DefaultPrng = .init(1);
    for (0..20_000) |_| {
        var bad: [512]u8 = undefined;
        @memcpy(bad[0..good.len], good);
        for (0..1 + random.random().uintLessThan(usize, 3)) |_| bad[random.random().uintLessThan(usize, good.len)] = random.random().int(u8);
        _ = session(bad[0..good.len]) catch continue;
    }
}
