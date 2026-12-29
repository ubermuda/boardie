//! Gives an email to a mail server.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const apart = @import("apart.zig");
const fetch = @import("fetch.zig");

/// The mail server, set up by whoever runs the app.
pub const Server = struct {
    host: []const u8,
    port: u16,
    username: []const u8,
    password: []const u8,
};

/// Everything about an email but its text.
pub const Letter = struct {
    server: Server,
    /// The name this server goes by.
    host: []const u8,
    from: []const u8,
    to: []const u8,
    length: usize = 0,
    seconds: i64,
};

pub const Trouble = error{ WrongAnswer, Refused, NoEncryption, NoKnownWayToSignIn };

/// Sends an email, and waits a limited time for the mail server. Each line of the text ends with \r\n, and none
/// starts with a dot, which would mean the end.
pub fn send(gpa: Allocator, io: Io, a: Allocator, letter: Letter, text: []const u8) !void {
    var job: Job = .{ .gpa = gpa, .io = io, .a = a, .letter = letter, .text = text };
    job.letter.length = text.len;
    var future = try io.concurrent(Job.run, .{&job});
    job.done.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(letter.seconds), .clock = .awake } }) catch {};
    defer if (job.said.len > 0) std.log.err("the mail server said: {s}", .{job.said});
    // Stops it when it is still busy.
    return future.cancel(io);
}

const Job = struct {
    gpa: Allocator,
    io: Io,
    a: Allocator,
    letter: Letter,
    text: []const u8,
    said: []const u8 = "",
    done: Io.Event = .unset,

    fn run(j: *Job) anyerror!void {
        defer j.done.set(j.io);
        if (builtin.is_test) {
            var from: Io.Reader = .fixed(j.text);
            return direct(j.io, j.a, j.letter, &from, &j.said);
        }
        _ = try apart.ask(j.gpa, j.io, j.a, .{ .email = j.letter }, .{ .bytes = j.text, .limit = 0, .said = &j.said });
    }
};

/// Sends it in this process, however long it takes. The text comes from a reader.
pub fn direct(io: Io, a: Allocator, x: Letter, text: *Io.Reader, said: *[]const u8) !void {
    const server = x.server;
    const stream = if (Io.net.IpAddress.parse(server.host, server.port)) |ip|
        try ip.connect(io, .{ .mode = .stream })
    else |_|
        try (try Io.net.HostName.init(server.host)).connect(io, server.port, .{ .mode = .stream });
    defer stream.close(io);
    const size = std.crypto.tls.max_ciphertext_record_len;
    var reader = stream.reader(io, try a.alloc(u8, size));
    var writer = stream.writer(io, try a.alloc(u8, size));
    var s: Session = .{ .a = a, .in = &reader.interface, .out = &writer.interface, .said = said };
    try s.deliver(io, x, text);
}

/// A conversation with a mail server.
pub const Session = struct {
    a: Allocator,
    in: *Io.Reader,
    out: *Io.Writer,
    under: ?*Io.Writer = null,
    safe: bool = false,
    said: *[]const u8,

    pub fn deliver(s: *Session, io: Io, x: Letter, text: *Io.Reader) !void {
        const a = s.a;
        if (x.server.port == 465) try s.secure(io, x.server.host);
        _ = try s.answer(220);
        var can = try s.hello(x.host);
        if (!s.safe) {
            if (can.tls) {
                try s.say("STARTTLS", .{});
                _ = try s.answer(220);
                try s.secure(io, x.server.host);
                can = try s.hello(x.host);
            } else if (x.server.username.len > 0) return error.NoEncryption; // a password never goes in plain text
        }
        if (x.server.username.len > 0) {
            const encoder = std.base64.standard.Encoder;
            const name, const password = .{ x.server.username, x.server.password };
            if (can.plain) {
                const both = try std.mem.concat(a, u8, &.{ "\x00", name, "\x00", password });
                try s.say("AUTH PLAIN {s}", .{encoder.encode(try a.alloc(u8, encoder.calcSize(both.len)), both)});
            } else if (can.login) {
                try s.say("AUTH LOGIN", .{});
                for ([_][]const u8{ name, password }) |v| {
                    _ = try s.answer(334);
                    try s.say("{s}", .{encoder.encode(try a.alloc(u8, encoder.calcSize(v.len)), v)});
                }
            } else return error.NoKnownWayToSignIn;
            _ = try s.answer(235);
        }
        try s.say("MAIL FROM:<{s}>", .{x.from});
        _ = try s.answer(250);
        try s.say("RCPT TO:<{s}>", .{x.to});
        _ = try s.answer(250);
        try s.say("DATA", .{});
        _ = try s.answer(354);
        try text.streamExact(s.out, x.length);
        try s.say(".", .{});
        _ = try s.answer(250);
        s.say("QUIT", .{}) catch {}; // it is sent already
    }

    fn say(s: *Session, comptime format: []const u8, args: anytype) !void {
        try s.out.print(format ++ "\r\n", args);
        try s.out.flush();
        if (s.under) |w| try w.flush();
    }

    /// Reads a whole answer. Any other code than the one that is hoped for is a mistake.
    fn answer(s: *Session, code: u16) ![]const u8 {
        var all: std.ArrayList(u8) = .empty;
        // An empty line counts too, or there could be any number of them.
        var size: usize = 0;
        while (size < 64 << 10) {
            const line = try s.in.takeDelimiterInclusive('\n');
            size += line.len;
            if (line.len < 4) return error.WrongAnswer;
            if ((std.fmt.parseInt(u16, line[0..3], 10) catch return error.WrongAnswer) != code) {
                s.said.* = try s.a.dupe(u8, std.mem.trimEnd(u8, line, "\r\n"));
                return error.Refused;
            }
            try all.appendSlice(s.a, line[4..]);
            if (line[3] != '-') return all.items;
        }
        return error.WrongAnswer;
    }

    const Can = struct { tls: bool = false, plain: bool = false, login: bool = false };

    fn hello(s: *Session, host: []const u8) !Can {
        try s.say("EHLO {s}", .{host});
        var out: Can = .{};
        var lines = std.mem.tokenizeAny(u8, try s.answer(250), "\r\n");
        while (lines.next()) |line| {
            var words = std.mem.tokenizeAny(u8, line, " =");
            const first = words.next() orelse continue;
            if (std.ascii.eqlIgnoreCase(first, "STARTTLS")) out.tls = true;
            if (std.ascii.eqlIgnoreCase(first, "AUTH")) while (words.next()) |w| {
                if (std.ascii.eqlIgnoreCase(w, "PLAIN")) out.plain = true;
                if (std.ascii.eqlIgnoreCase(w, "LOGIN")) out.login = true;
            };
        }
        return out;
    }

    /// Goes on over TLS. What came before that is forgotten, because anyone can have sent it.
    fn secure(s: *Session, io: Io, host: []const u8) !void {
        s.in.tossBuffered();
        const Tls = struct { client: std.crypto.tls.Client, bundle: std.crypto.Certificate.Bundle, lock: Io.RwLock };
        const t = try s.a.create(Tls);
        t.bundle = .empty;
        t.lock = .init;
        const now = Io.Clock.real.now(io);
        try t.bundle.rescan(s.a, io, now);
        var random: [std.crypto.tls.Client.Options.entropy_len]u8 = undefined;
        try io.randomSecure(&random);
        const size = std.crypto.tls.max_ciphertext_record_len;
        t.client = try .init(s.in, s.out, .{
            .host = .{ .explicit = host },
            .ca = .{ .bundle = .{ .gpa = s.a, .io = io, .lock = &t.lock, .bundle = &t.bundle } },
            .read_buffer = try s.a.alloc(u8, size),
            .write_buffer = try s.a.alloc(u8, size),
            .entropy = &random,
            .realtime_now = now,
        });
        s.under = s.out;
        s.in = &t.client.reader;
        s.out = &t.client.writer;
        s.safe = true;
    }
};
