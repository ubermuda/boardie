//! Asks other servers from a process of its own. Anybody can choose some of those servers, and what they
//! answer goes through a lot of code that isn't ours: for encrypted connections, certificates, HTTP, and
//! compression. When any of it ends the program, only this process is gone, and nobody notices.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const fetch = @import("fetch.zig");
const titles = @import("titles.zig");
const Url = @import("url.zig").Url;

/// The command that starts it, which only the server itself uses.
pub const command = "ask-another-server";

pub const Question = union(enum) {
    page: fetch.Ask,
    title: struct { url: Url, which: titles.Which, own: []const u8 },
};

const Reply = struct { problem: []const u8 = "", answer: fetch.Answer = .{ .status = 0, .body = "" } };

/// What can go wrong that is worth a name in the log.
const Trouble = std.http.Client.RequestError || std.http.Client.Request.ReceiveHeadError || std.Uri.ParseError || error{ TooLarge, InsideANetwork, NoAddress, NoUsefulAnswer };

/// Whether this is such a process.
var only_asks = false;

/// Ends it without a word, since whoever chose the other server could fill the log with them.
pub fn crash(message: []const u8, at: ?usize) noreturn {
    if (only_asks) std.c._exit(3);
    std.debug.defaultPanic(message, at);
}

extern "c" fn alarm(seconds: c_uint) c_uint;

/// Gives a question to a new process, and waits for its answer. Whoever cancels this ends the process.
pub fn ask(gpa: Allocator, io: Io, a: Allocator, question: Question) anyerror!fetch.Answer {
    // Nothing of what the server knows goes along, such as the password of its database.
    var nothing: std.process.Environ.Map = .init(gpa);
    defer nothing.deinit();
    var child = try std.process.spawn(io, .{
        .argv = &.{ "/proc/self/exe", command },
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
        try child.stdin.?.writeStreamingAll(io, try std.json.Stringify.valueAlloc(a, question, .{}));
    }
    var room: [16 << 10]u8 = undefined;
    var out = child.stdout.?.readerStreaming(io, &room);
    const most: usize = switch (question) {
        .page => |x| x.limit,
        .title => 1 << 20,
    };
    // Room for the rest of it too, which is all from the head of an answer.
    const all = out.interface.allocRemaining(a, .limited(most + (1 << 20))) catch return error.NoUsefulAnswer;
    const end = std.mem.findScalar(u8, all, '\n') orelse return error.NoUsefulAnswer;
    var reply = std.json.parseFromSliceLeaky(Reply, a, all[0..end], .{}) catch return error.NoUsefulAnswer;
    if (reply.problem.len > 0) {
        inline for (comptime std.meta.fieldNames(Trouble)) |name| if (std.mem.eql(u8, reply.problem, name)) return @field(anyerror, name);
        return error.NoUsefulAnswer;
    }
    reply.answer.body = all[end + 1 ..];
    return reply.answer;
}

/// What the new process does.
pub fn main(gpa: Allocator, io: Io, a: Allocator) !void {
    only_asks = true;
    // In case the server is gone before it can end this.
    _ = alarm(60);
    var room: [16 << 10]u8 = undefined;
    var in = Io.File.stdin().readerStreaming(io, &room);
    const question = try std.json.parseFromSliceLeaky(Question, a, try in.interface.allocRemaining(a, .limited(16 << 20)), .{});
    var reply: Reply = .{};
    if (switch (question) {
        .page => |x| fetch.direct(gpa, io, a, x),
        .title => |x| titles.direct(gpa, io, a, x.which, x.own, x.url),
    }) |answer| reply.answer = answer else |e| reply.problem = @errorName(e);
    const body = reply.answer.body;
    reply.answer.body = "";
    try Io.File.stdout().writeStreamingAll(io, try std.json.Stringify.valueAlloc(a, reply, .{}));
    try Io.File.stdout().writeStreamingAll(io, "\n");
    try Io.File.stdout().writeStreamingAll(io, body);
}
