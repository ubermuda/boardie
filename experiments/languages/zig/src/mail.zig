//! Sends email through the server set up by whoever runs the app.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;
const Smtp = @import("config.zig").Config.Smtp;

pub const Email = struct {
    subject: []const u8,
    text: []const u8,
    /// Nothing for an email that only says something.
    button: []const u8 = "",
    link: []const u8 = "",
    code: []const u8 = "",
    note: []const u8,
    /// Something else they can do, as a small link under the note.
    other: []const u8 = "",
    other_link: []const u8 = "",
};

/// What is above a code, to type instead of using the button.
const or_type = "Or type this code where you asked for it:";

pub const Mailer = struct {
    smtp: Smtp,
    /// The address of this install, and only its name.
    home: []const u8,
    host: []const u8,

    /// Sends an email, and waits a limited time for the mail server.
    pub fn send(x: *const Mailer, gpa: Allocator, io: Io, to: []const u8, email: Email, seconds: i64) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var job: Job = .{ .x = x, .a = arena.allocator(), .io = io, .to = to, .text = try x.message(arena.allocator(), io, to, email) };
        var future = try io.concurrent(Job.run, .{&job});
        job.done.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(seconds), .clock = .awake } }) catch {};
        return future.cancel(io);
    }

    const Job = struct {
        x: *const Mailer,
        a: Allocator,
        io: Io,
        to: []const u8,
        text: []const u8,
        done: Io.Event = .unset,

        fn run(j: *Job) anyerror!void {
            defer j.done.set(j.io);
            try j.x.deliver(j.a, j.io, j.to, j.text);
        }
    };

    fn deliver(x: *const Mailer, a: Allocator, io: Io, to: []const u8, text: []const u8) !void {
        const stream = if (Io.net.IpAddress.parse(x.smtp.host, x.smtp.port)) |ip|
            try ip.connect(io, .{ .mode = .stream })
        else |_|
            try (try Io.net.HostName.init(x.smtp.host)).connect(io, x.smtp.port, .{ .mode = .stream });
        defer stream.close(io);
        const size = std.crypto.tls.max_ciphertext_record_len;
        var reader = stream.reader(io, try a.alloc(u8, size));
        var writer = stream.writer(io, try a.alloc(u8, size));
        var s: Session = .{ .a = a, .in = &reader.interface, .out = &writer.interface };
        if (x.smtp.port == 465) try s.secure(io, x.smtp.host);
        _ = try s.answer(220);
        var can = try s.hello(x.host);
        if (!s.safe) {
            if (can.tls) {
                try s.say("STARTTLS", .{});
                _ = try s.answer(220);
                try s.secure(io, x.smtp.host);
                can = try s.hello(x.host);
            } else if (x.smtp.username.len > 0) return error.NoEncryption; // a password never goes in plain text
        }
        if (x.smtp.username.len > 0) {
            const encoder = std.base64.standard.Encoder;
            const name, const password = .{ x.smtp.username, x.smtp.password };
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
        try s.say("MAIL FROM:<{s}>", .{(try Person.parse(x.smtp.from)).address});
        _ = try s.answer(250);
        try s.say("RCPT TO:<{s}>", .{to});
        _ = try s.answer(250);
        try s.say("DATA", .{});
        _ = try s.answer(354);
        try s.say("{s}.", .{text});
        _ = try s.answer(250);
        s.say("QUIT", .{}) catch {}; // it is sent already
    }

    /// The whole email. No line of it starts with a dot, which would mean the end.
    fn message(x: *const Mailer, a: Allocator, io: Io, to: []const u8, e: Email) ![]const u8 {
        const from = try Person.parse(x.smtp.from);
        for ([_][]const u8{ to, from.address, from.name }) |v| for (v) |c| if (c < ' ' or c == 0x7f or c == '<' or c == '>') return error.WrongAddress;
        const domain = from.address[1 + (std.mem.findScalar(u8, from.address, '@') orelse return error.WrongAddress) ..];
        var random: [16]u8 = undefined;
        try io.randomSecure(&random);
        const now = Io.Clock.real.now(io).toSeconds();
        var out: std.ArrayList(u8) = .empty;
        const encoder = std.base64.standard.Encoder;
        try out.print(a, "Date: {s}\r\nMIME-Version: 1.0\r\nMessage-ID: <{x}@{s}>\r\nSubject: {s}\r\n", .{ try date(a, now), random, domain, e.subject });
        if (from.name.len > 0) try out.print(a, "From: =?UTF-8?B?{s}?= <{s}>\r\n", .{ encoder.encode(try a.alloc(u8, encoder.calcSize(from.name.len)), from.name), from.address }) else try out.print(a, "From: <{s}>\r\n", .{from.address});
        try out.print(a, "To: <{s}>\r\nContent-Type: multipart/related;\r\n boundary=\"r{x}\"\r\n\r\n--r{x}\r\n", .{ to, random, random });
        try out.print(a, "Content-Type: multipart/alternative;\r\n boundary=\"a{x}\"\r\n\r\n--a{x}\r\n", .{ random, random });
        const text = "Content-Type: text/{s}; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n";
        try out.print(a, text, .{"plain"});
        var plain: std.ArrayList(u8) = .empty;
        try plain.print(a, "{s}\n\n", .{e.text});
        if (e.link.len > 0) try plain.print(a, "{s}:\n{s}\n\n", .{ e.button, e.link });
        if (e.code.len > 0) try plain.print(a, or_type ++ "\n{s}\n\n", .{e.code});
        try plain.print(a, "{s}\n\n", .{e.note});
        if (e.other.len > 0) try plain.print(a, "{s}:\n{s}\n\n", .{ e.other, e.other_link });
        try plain.print(a, "Sent by Boardie at {s}\n", .{x.home});
        try quoted(a, &out, plain.items);
        try out.print(a, "\r\n--a{x}\r\n" ++ text, .{ random, "html" });
        try quoted(a, &out, try page(a, .{
            .Subject = e.subject,
            .Text = e.text,
            .Button = e.button,
            .Link = e.link,
            .Note = e.note,
            .Code = e.code,
            .Other = e.other,
            .OtherLink = e.other_link,
            .OrType = @as([]const u8, or_type),
            .Home = x.home,
            .Bird = try std.mem.concat(a, u8, &.{ "bird@", domain }),
            .BirdDark = try std.mem.concat(a, u8, &.{ "bird-dark@", domain }),
        }));
        try out.print(a, "\r\n--a{x}--\r\n", .{random});
        // They travel inside the email, because nothing loads from a server.
        inline for (.{ "bird", "bird-dark" }) |name| {
            const bytes = @embedFile(name ++ ".png");
            try out.print(a, "\r\n--r{x}\r\nContent-Type: image/png; name=\"{s}.png\"\r\nContent-Disposition: inline; filename=\"{s}.png\"\r\nContent-ID: <{s}@{s}>\r\nContent-Transfer-Encoding: base64\r\n\r\n", .{ random, name, name, name, domain });
            const text64 = encoder.encode(try a.alloc(u8, encoder.calcSize(bytes.len)), bytes);
            var i: usize = 0;
            while (i < text64.len) : (i += 76) try out.print(a, "{s}\r\n", .{text64[i..@min(i + 76, text64.len)]});
        }
        try out.print(a, "\r\n--r{x}--\r\n", .{random});
        return out.items;
    }
};

const Person = struct {
    name: []const u8,
    address: []const u8,

    /// Reads boardie@example.com, or Boardie <boardie@example.com>.
    fn parse(s: []const u8) !Person {
        const open = std.mem.findScalar(u8, s, '<') orelse return .{ .name = "", .address = std.mem.trim(u8, s, " ") };
        const close = std.mem.findScalarPos(u8, s, open, '>') orelse return error.WrongAddress;
        return .{ .name = std.mem.trim(u8, s[0..open], " \""), .address = s[open + 1 .. close] };
    }
};

/// A conversation with a mail server.
const Session = struct {
    a: Allocator,
    in: *Io.Reader,
    out: *Io.Writer,
    under: ?*Io.Writer = null,
    safe: bool = false,

    fn say(s: *Session, comptime format: []const u8, args: anytype) !void {
        try s.out.print(format ++ "\r\n", args);
        try s.out.flush();
        if (s.under) |w| try w.flush();
    }

    /// Reads a whole answer. Any other code than the one that is hoped for is a mistake.
    fn answer(s: *Session, code: u16) ![]const u8 {
        var all: std.ArrayList(u8) = .empty;
        while (all.items.len < 64 << 10) {
            const line = try s.in.takeDelimiterInclusive('\n');
            if (line.len < 4) return error.WrongAnswer;
            if (try std.fmt.parseInt(u16, line[0..3], 10) != code) {
                std.log.err("the mail server said: {s}", .{std.mem.trimEnd(u8, line, "\r\n")});
                return error.Refused;
            }
            try all.appendSlice(s.a, line[4..]);
            if (line[3] != '-') return all.items;
        }
        return error.WrongAnswer;
    }

    fn hello(s: *Session, host: []const u8) !struct { tls: bool, plain: bool, login: bool } {
        try s.say("EHLO {s}", .{host});
        var out: @typeInfo(@typeInfo(@TypeOf(hello)).@"fn".return_type.?).error_union.payload = .{ .tls = false, .plain = false, .login = false };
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

/// Fills in the page that the Go server uses too.
fn page(a: Allocator, values: anytype) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest: []const u8 = @embedFile("email.html");
    while (std.mem.find(u8, rest, "{{")) |at| {
        try out.appendSlice(a, rest[0..at]);
        const end = std.mem.findPos(u8, rest, at, "}}").?;
        const what = rest[at + 2 .. end];
        if (eql(u8, what, "end")) {
            rest = rest[end + 2 ..];
            continue;
        }
        // These are all the questions that the page asks, and none is inside another.
        const wanted: ?bool = if (eql(u8, what, "if .Link"))
            values.Link.len > 0
        else if (eql(u8, what, "if .Code"))
            values.Code.len > 0
        else if (eql(u8, what, "if .Other"))
            values.Other.len > 0
        else if (eql(u8, what, "if and .Link (not .Code)")) values.Link.len > 0 and values.Code.len == 0 else null;
        if (wanted) |yes| {
            rest = rest[if (yes) end + 2 else std.mem.findPos(u8, rest, end, "{{end}}").?..];
            continue;
        }
        const name = what[1..];
        inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |f| {
            if (eql(u8, f, name)) for (@as([]const u8, @field(values, f))) |c| switch (c) {
                '<' => try out.appendSlice(a, "&lt;"),
                '>' => try out.appendSlice(a, "&gt;"),
                '&' => try out.appendSlice(a, "&amp;"),
                '"' => try out.appendSlice(a, "&#34;"),
                '\'' => try out.appendSlice(a, "&#39;"),
                else => try out.append(a, c),
            };
        }
        rest = rest[end + 2 ..];
    }
    try out.appendSlice(a, rest);
    return out.items;
}

/// Text as it goes in an email, in lines of at most 76 plain characters.
fn quoted(a: Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    var column: usize = 0;
    for (s, 0..) |c, i| {
        if (c == '\n') {
            try out.appendSlice(a, "\r\n");
            column = 0;
            continue;
        }
        const last = i + 1 == s.len or s[i + 1] == '\n';
        const plain = c >= ' ' and c <= '~' and c != '=' and !(c == ' ' and last) and !(c == '.' and column == 0);
        if (column + @as(usize, if (plain) 1 else 3) > 75) {
            try out.appendSlice(a, "=\r\n");
            column = 0;
        }
        if (plain and !(c == '.' and column == 0)) {
            try out.append(a, c);
            column += 1;
        } else {
            try out.print(a, "={X:0>2}", .{c});
            column += 3;
        }
    }
}

fn date(a: Allocator, seconds: i64) ![]const u8 {
    const t: std.time.epoch.EpochSeconds = .{ .secs = @intCast(seconds) };
    const year = t.getEpochDay().calculateYearDay();
    const month = year.calculateMonthDay();
    const time = t.getDaySeconds();
    const days = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" }; // 1 January 1970 was a Thursday
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    return std.fmt.allocPrint(a, "{s}, {d} {s} {d} {d:0>2}:{d:0>2}:{d:0>2} +0000", .{ days[t.getEpochDay().day % 7], @as(u8, month.day_index) + 1, months[month.month.numeric() - 1], year.year, time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute() });
}

test "an email" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("Sat, 26 Dec 2026 16:00:05 +0000", try date(a, 1798300805));
    const x: Mailer = .{ .smtp = .{ .host = "localhost", .port = 25, .username = "", .password = "", .from = "Boardie <boardie@example.com>" }, .home = "https://b.example.com", .host = "b.example.com" };
    const link = "https://b.example.com/reset#a-secret_1";
    const e: Email = .{ .subject = "A title", .text = "Some <b>text", .button = "Go on", .link = link, .note = "It’s a note" };
    const text = try x.message(a, t.io, "sam@example.com", e);
    try t.expect(std.mem.find(u8, text, "Some <b>text\r\n\r\nGo on:\r\n" ++ link ++ "\r\n\r\nIt=E2=80=99s a note\r\n") != null);
    const plain = try std.mem.replaceOwned(u8, a, text, "=\r\n", "");
    for ([_][]const u8{ "A title</h1>", "Some &lt;b&gt;text", "Go on</a>", "href=3D\"" ++ link ++ "\"", "cid:bird-dark@example.com", "Content-ID: <bird-dark@example.com>" }) |s| try t.expect(std.mem.find(u8, plain, s) != null);
    var lines = std.mem.splitSequence(u8, text, "\r\n");
    while (lines.next()) |l| {
        try t.expect(l.len <= 998 and std.mem.findAny(u8, l, "\r\n") == null);
        try t.expect(!std.mem.startsWith(u8, l, "."));
    }
    try t.expect(std.mem.find(u8, plain, "{{") == null);
    try t.expect(std.mem.find(u8, plain, "If the button") != null and std.mem.find(u8, plain, or_type) == null);
    var with = e;
    with.code = "012345";
    const coded = try std.mem.replaceOwned(u8, a, try x.message(a, t.io, "sam@example.com", with), "=\r\n", "");
    for ([_][]const u8{ link ++ "\r\n\r\n" ++ or_type ++ "\r\n012345\r\n\r\nIt", ">012345</p>" }) |s| try t.expect(std.mem.find(u8, coded, s) != null);
    try t.expect(std.mem.find(u8, coded, "If the button") == null and std.mem.find(u8, coded, "{{") == null);
    const says: Email = .{ .subject = "A title", .text = "Some text", .note = "A note", .other = "No thanks", .other_link = "https://b.example.com/no?a=1&b=2" };
    const said = try std.mem.replaceOwned(u8, a, try x.message(a, t.io, "sam@example.com", says), "=\r\n", "");
    for ([_][]const u8{ "Some text\r\n\r\nA note\r\n\r\nNo thanks:\r\nhttps://b.example.com/no?a=3D1&b=3D2\r\n\r\nSent", "href=3D\"https://b.example.com/no?a=3D1&amp;b=3D2\"", ">No thanks</a>" }) |s| try t.expect(std.mem.find(u8, said, s) != null);
    try t.expect(std.mem.find(u8, said, "If the button") == null and std.mem.find(u8, said, "bgcolor=3D\"#5370ac\"") == null and std.mem.find(u8, said, "{{") == null);
    try t.expectError(error.WrongAddress, x.message(a, t.io, "sam@example.com>\r\nBcc: <x@y.z", e));
}
