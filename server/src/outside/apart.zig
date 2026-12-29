//! Asks other servers from a process of its own. Anybody can choose some of those servers, and what they
//! answer goes through a lot of code that isn't ours: for encrypted connections, certificates, HTTP, and
//! compression. When any of it ends the program, only this process is gone, and nobody notices.
//!
//! The question is one line of JSON, and then what is to be sent on. So is the answer, and its body comes in
//! pieces: how long each is, and then the piece. The last one is empty, so an answer that was cut off shows.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const fetch = @import("fetch.zig");
const titles = @import("titles.zig");
const s3 = @import("s3.zig");
const smtp = @import("smtp.zig");
const Url = @import("address").url.Url;

/// The command that starts it, which only the server itself uses.
pub const command = "ask-another-server";

pub const Question = union(enum) {
    page: fetch.Ask,
    title: struct { url: Url, which: titles.Which, own: []const u8 },
    file: s3.Signed,
    email: smtp.Letter,

    /// How long it may take at most, in seconds. The server gives up before that.
    fn patience(q: Question) c_uint {
        return switch (q) {
            .page => |x| @intCast(x.seconds + 10),
            .title => 15,
            .file => s3.patience + 10,
            .email => |x| @intCast(x.seconds + 10),
        };
    }
};

/// What goes with a question, and what to do with the answer.
pub const More = struct {
    bytes: []const u8 = "",
    /// This much of a file, after the bytes.
    file: ?Io.File = null,
    length: u64 = 0,
    /// The most that is kept of an answer in memory.
    limit: usize,
    /// Where the body goes instead when the status is 200, however long it is.
    to: ?Io.File = null,
    /// Gets what a mail server said when it refused.
    said: ?*[]const u8 = null,
};

const Reply = struct { problem: []const u8 = "", said: []const u8 = "", answer: fetch.Answer = .{ .status = 0, .body = "" } };

/// What can go wrong that is worth a name in the log.
const Trouble = std.http.Client.RequestError || std.http.Client.Request.ReceiveHeadError || std.Uri.ParseError || std.crypto.tls.Client.InitError || smtp.Trouble || error{ TooLarge, InsideANetwork, NoAddress, NoUsefulAnswer };

/// The longest first line, of a question or an answer.
const max_line = 16 << 20;
/// No piece is larger.
const max_piece = 32 << 10;

/// Whether this is such a process.
var only_asks = false;

/// Ends it without a word, since whoever chose the other server could fill the log with them.
pub fn crash(message: []const u8, at: ?usize) noreturn {
    if (only_asks) std.c._exit(3);
    std.debug.defaultPanic(message, at);
}

extern "c" fn alarm(seconds: c_uint) c_uint;

/// Gives a question to a new process, and waits for its answer. Whoever cancels this ends the process.
pub fn ask(gpa: Allocator, io: Io, a: Allocator, question: Question, more: More) anyerror!fetch.Answer {
    // Nothing of what the server knows goes along, such as the password of its database.
    var nothing: std.process.Environ.Map = .init(gpa);
    defer nothing.deinit();
    const self = if (@import("builtin").os.tag == .linux) "/proc/self/exe" else try std.process.executablePathAlloc(io, a);
    var child = try std.process.spawn(io, .{
        .argv = &.{ self, command },
        .environ_map = &nothing,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    });
    defer {
        // The library would ask it to stop, and it may not be listening.
        std.posix.kill(child.id.?, .KILL) catch {};
        child.kill(io);
    }
    {
        defer {
            child.stdin.?.close(io);
            child.stdin = null;
        }
        // It may have stopped listening because something went wrong. Then its answer says what.
        send(io, a, child.stdin.?, question, more) catch |e| if (e != error.WriteFailed) return e;
    }
    var room: [max_piece]u8 = undefined;
    var out = child.stdout.?.readerStreaming(io, &room);
    return receive(io, a, &out.interface, more);
}

fn send(io: Io, a: Allocator, to: Io.File, question: Question, more: More) !void {
    var room: [max_piece]u8 = undefined;
    var out = to.writerStreaming(io, &room);
    const w = &out.interface;
    try w.writeAll(try std.json.Stringify.valueAlloc(a, question, .{}));
    try w.writeByte('\n');
    try w.writeAll(more.bytes);
    if (more.file) |f| {
        var piece: [max_piece]u8 = undefined;
        var sent: u64 = 0;
        while (sent < more.length) {
            const n = try f.readPositionalAll(io, piece[0..@intCast(@min(piece.len, more.length - sent))], sent);
            if (n == 0) return error.EndOfStream;
            try w.writeAll(piece[0..n]);
            sent += n;
        }
    }
    try w.flush();
}

/// Reads the answer of the other process. That isn't trusted either.
pub fn receive(io: Io, a: Allocator, in: *Io.Reader, more: More) anyerror!fetch.Answer {
    const reply = std.json.parseFromSliceLeaky(Reply, a, line(a, in) catch |e| return if (e == error.OutOfMemory) e else error.NoUsefulAnswer, .{}) catch return error.NoUsefulAnswer;
    if (more.said) |x| x.* = reply.said;
    if (reply.problem.len > 0) {
        inline for (comptime std.meta.fieldNames(Trouble)) |name| if (std.mem.eql(u8, reply.problem, name)) return @field(anyerror, name);
        return error.NoUsefulAnswer;
    }
    var answer = reply.answer;
    const to = if (answer.status == 200) more.to else null;
    var kept: std.ArrayList(u8) = .empty;
    var at: u64 = 0;
    while (true) {
        const n = in.takeInt(u32, .little) catch return error.NoUsefulAnswer;
        if (n == 0) break;
        if (n > max_piece) return error.NoUsefulAnswer;
        const piece = in.take(n) catch return error.NoUsefulAnswer;
        if (to) |f| try f.writePositionalAll(io, piece, at) else {
            if (n > more.limit - kept.items.len) return error.TooLarge;
            try kept.appendSlice(a, piece);
        }
        at += n;
    }
    answer.body = kept.items;
    return answer;
}

/// Everything up to the end of a line, which is longer than what the reader holds.
fn line(a: Allocator, in: *Io.Reader) ![]const u8 {
    var all: Io.Writer.Allocating = .init(a);
    _ = in.streamDelimiterLimit(&all.writer, '\n', .limited(max_line)) catch |e| return if (e == error.WriteFailed) error.OutOfMemory else e;
    if (try in.takeByte() != '\n') return error.NoUsefulAnswer;
    return all.written();
}

/// Writes an answer as the server expects it.
pub const Sender = struct {
    w: *Io.Writer,

    pub fn head(s: Sender, status: u16) !void {
        return s.reply(.{ .answer = .{ .status = status, .body = "" } });
    }

    pub fn some(s: Sender, bytes: []const u8) !void {
        var rest = bytes;
        while (rest.len > 0) {
            const n = @min(rest.len, max_piece);
            try s.w.writeInt(u32, @intCast(n), .little);
            try s.w.writeAll(rest[0..n]);
            rest = rest[n..];
        }
    }

    fn end(s: Sender) !void {
        try s.w.writeInt(u32, 0, .little);
        try s.w.flush();
    }

    fn reply(s: Sender, x: Reply) !void {
        try std.json.Stringify.value(x, .{}, s.w);
        try s.w.writeByte('\n');
    }
};

/// What the new process does.
pub fn main(gpa: Allocator, io: Io, a: Allocator) !void {
    return answerOne(gpa, io, a, true);
}

/// The admin program only checks the public address and sends mail.
pub fn answerOne(gpa: Allocator, io: Io, a: Allocator, comptime all: bool) !void {
    only_asks = true;
    // In case the server is gone before it can end this.
    _ = alarm(60);
    var room: [max_piece]u8 = undefined;
    var stdin = Io.File.stdin().readerStreaming(io, &room);
    const in = &stdin.interface;
    const question = try std.json.parseFromSliceLeaky(Question, a, try line(a, in), .{});
    _ = alarm(question.patience());
    var out_room: [max_piece]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &out_room);
    const to: Sender = .{ .w = &stdout.interface };
    var reply: Reply = .{};
    if (switch (question) {
        .page => |x| fetch.direct(gpa, io, a, x),
        .title => |x| if (all) titles.direct(gpa, io, a, x.which, x.own, x.url) else error.Unsupported,
        .file => |x| if (!all) error.Unsupported else if (s3.direct(gpa, io, x, in, to)) return to.end() else |e| e,
        .email => |x| if (smtp.direct(io, a, x, in, &reply.said)) @as(fetch.Answer, .{ .status = 200, .body = "" }) else |e| e,
    }) |answer| reply.answer = answer else |e| reply.problem = @errorName(e);
    const body = reply.answer.body;
    reply.answer.body = "";
    try to.reply(reply);
    try to.some(body);
    try to.end();
}

const Test = struct {
    fn read(a: Allocator, bytes: []const u8, more: More) !fetch.Answer {
        // As small as it can be, so that nothing depends on all of it being there at once.
        var room: [max_piece]u8 = undefined;
        var calls = [_]std.testing.Reader.Call{ .{ .buffer = bytes[0 .. bytes.len / 2] }, .{ .buffer = bytes[bytes.len / 2 ..] } };
        var in: std.testing.Reader = .init(&room, &calls);
        return receive(std.testing.io, a, &in.interface, more);
    }
};

test "answers of the other process" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var all: Io.Writer.Allocating = .init(a);
    const to: Sender = .{ .w = &all.writer };
    const body = try a.alloc(u8, 70_000);
    for (body, 0..) |*c, i| c.* = @truncate(i / 7);
    try to.head(200);
    try to.some(body);
    try to.end();
    const got = try Test.read(a, all.written(), .{ .limit = body.len });
    try t.expectEqual(200, got.status);
    try t.expectEqualStrings(body, got.body);
    try t.expectError(error.TooLarge, Test.read(a, all.written(), .{ .limit = body.len - 1 }));
    // One that was cut off is never taken for all of it.
    for ([_]usize{ 0, 1, 20, 100, 40_000, all.written().len - 4, all.written().len - 1 }) |n| {
        try t.expectError(error.NoUsefulAnswer, Test.read(a, all.written()[0..n], .{ .limit = body.len }));
    }

    // A file only gets what was asked for, and not what a server says about a mistake.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const f = try tmp.dir.createFile(t.io, "x", .{ .read = true });
    defer f.close(t.io);
    const saved = try Test.read(a, all.written(), .{ .limit = 5, .to = f });
    try t.expectEqualStrings("", saved.body);
    try t.expectEqualStrings(body, try tmp.dir.readFileAlloc(t.io, "x", a, .unlimited));
    all.clearRetainingCapacity();
    try to.head(404);
    try to.some("gone");
    try to.end();
    try t.expectEqualStrings("gone", (try Test.read(a, all.written(), .{ .limit = 5, .to = f })).body);

    all.clearRetainingCapacity();
    try to.reply(.{ .problem = "Refused", .said = "550 no" });
    var said: []const u8 = "";
    try t.expectError(error.Refused, Test.read(a, all.written(), .{ .limit = 5, .said = &said }));
    try t.expectEqualStrings("550 no", said);
}
