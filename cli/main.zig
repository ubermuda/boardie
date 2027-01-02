//! One CLI invocation. Commands share one session and an arena until exit.
const std = @import("std");
const commands = @import("commands.zig").commands;
const Command = @import("commands.zig").Command;
const api = @import("api.zig");
const auth = @import("auth.zig");
const completion = @import("completion.zig");
const Io = std.Io;
pub const S = []const u8;
pub const V = std.json.Value;
pub const Strings = std.ArrayList(S);
pub var a: std.mem.Allocator = undefined;
pub var io: Io = undefined;
pub var env: *std.process.Environ.Map = undefined;
pub var http: std.http.Client = undefined;
pub var board: S = "";
pub var args: []const S = &.{};
pub var path: S = "";
pub var json = false;
pub var code: u8 = 1;
pub var message: S = "";
pub const version = @import("version").text;
var options: std.StringHashMapUnmanaged(Strings) = .empty;

pub fn main(init: std.process.Init) !u8 {
    a = init.arena.allocator();
    io = init.io;
    env = init.environ_map;
    http = .{ .io = io, .allocator = init.gpa };
    defer http.deinit();
    @import("network.zig").init();
    const argv = try init.minimal.args.toSlice(a);
    const testing = @import("version").testing;
    if (testing and argv.len > 1 and eq(argv[1], "--examples")) {
        for (commands) |cmd| {
            const i = std.mem.find(u8, cmd.help, "Examples:\n") orelse continue;
            const text = cmd.help[i + 10 ..];
            try line("{s}", .{text[0 .. std.mem.find(u8, text, "\n\n") orelse text.len]});
        }
        return 0;
    }
    if (argv.len > 1 and (eq(argv[1], "__complete") or eq(argv[1], "__completeplain"))) {
        try completion.answer(argv[2..], eq(argv[1], "__complete"));
        return 0;
    }
    const validate = testing and argv.len > 1 and eq(argv[1], "--validate");
    run(argv[if (validate) @as(usize, 2) else 1..], validate) catch |err| {
        const msg = if (err == error.Refused) message else fmt("It didn't work: {s}.", .{why(err)});
        Io.File.stderr().writeStreamingAll(io, fmt("{s}\n", .{clean(msg)})) catch {};
        return if (err == error.Refused) code else 1;
    };
    return 0;
}

pub fn fmt(comptime pattern: S, params: anytype) S {
    return a.print(pattern, params) catch @panic("out of memory");
}
pub fn eq(x: S, y: S) bool {
    return std.mem.eql(u8, x, y);
}
pub fn first(x: S, other: S) S {
    return if (x.len == 0) other else x;
}
pub fn trim(x: S) S {
    return std.mem.trim(u8, x, " \n\r\t");
}
pub fn join(parts: []const S, sep: S) S {
    return std.mem.join(a, sep, parts) catch @panic("out of memory");
}
pub fn cat(parts: []const S) S {
    return join(parts, "");
}
pub fn fail(n: u8, comptime pattern: S, params: anytype) error{Refused} {
    code = n;
    message = fmt(pattern, params);
    return error.Refused;
}
/// What an error means, to put behind a colon.
pub fn why(err: anyerror) S {
    return switch (err) {
        error.FileNotFound => "it doesn't exist",
        error.AccessDenied, error.PermissionDenied => "you don't have permission",
        error.IsDir => "it is a folder",
        error.NotDir => "a part of its path isn't a folder",
        error.NoSpaceLeft, error.DiskQuota => "the disk is full",
        error.ReadOnlyFileSystem => "nothing can be written there",
        error.FileTooBig, error.StreamTooLong => "it is too large",
        error.NoHomeDirectory => "your home folder isn't known, because HOME isn't set",
        error.InvalidAddress => "the address isn't right",
        error.ConnectionRefused => "nothing answers there",
        error.NoAddressReturned, error.UnknownHostName => "no computer has that name",
        error.HostUnreachable, error.NetworkUnreachable, error.NetworkDown, error.AddressUnavailable => "there is no way to it on this network",
        error.Timeout, error.Silent => "it took too long to answer",
        error.NameServerFailure, error.ResolvConfParseFailed, error.DetectingNetworkConfigurationFailed => "looking up its name failed",
        error.ConnectionResetByPeer, error.EndOfStream, error.ReadFailed, error.WriteFailed, error.HttpConnectionClosing => "the connection ended",
        else => @errorName(err),
    };
}
pub fn clean(s: S) S {
    const buf = a.alloc(u8, s.len) catch @panic("out of memory");
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if ((ch < 32 and ch != '\n' and ch != '\t') or ch == 127) continue;
        if (ch == 0xc2 and i + 1 < s.len and s[i + 1] >= 128 and s[i + 1] < 160) {
            i += 1;
            continue;
        }
        buf[n] = ch;
        n += 1;
    }
    return buf[0..n];
}
pub fn line(comptime pattern: S, params: anytype) !void {
    try Io.File.stdout().writeStreamingAll(io, clean(fmt(pattern ++ "\n", params)));
}
pub fn note(comptime pattern: S, params: anytype) !void {
    try Io.File.stderr().writeStreamingAll(io, clean(fmt(pattern, params)));
}
pub fn encode(value: anytype) S {
    return std.json.Stringify.valueAlloc(a, value, .{}) catch @panic("out of memory");
}
pub fn print(value: anytype) !void {
    const text = try std.json.Stringify.valueAlloc(a, value, .{ .whitespace = .indent_2 });
    try line("{s}", .{text});
}
pub fn say(value: anytype, comptime pattern: S, params: anytype) !void {
    if (json) return print(value);
    return line(pattern, params);
}
pub fn field(value: V, key: S) V {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}
pub fn str(value: V, key: S) S {
    const f = field(value, key);
    return if (f == .string) f.string else "";
}
pub fn num(value: V, key: S) i64 {
    const f = field(value, key);
    return if (f == .integer) f.integer else 0;
}
pub fn yes(value: V, key: S) bool {
    const f = field(value, key);
    return f == .bool and f.bool;
}
pub fn list(value: V) []const V {
    return if (value == .array) value.array.items else &.{};
}
pub fn rows(value: V, key: S) []const V {
    return list(field(value, key));
}
pub fn object() V {
    return .{ .object = .empty };
}
pub fn put(value: *V, key: S, f: V) void {
    value.object.put(a, key, f) catch @panic("out of memory");
}
pub fn set(value: *V, key: S, x: S) void {
    put(value, key, .{ .string = x });
}
pub fn some(value: *V, key: S, x: S) void {
    if (x.len > 0) set(value, key, x);
}
pub fn parse(s: S) !V {
    return std.json.parseFromSliceLeaky(V, a, s, .{ .allocate = .alloc_always, .duplicate_field_behavior = .use_last });
}

pub fn values(key: S) []const S {
    return if (options.get(key)) |v| v.items else &.{};
}
pub fn has(key: S) bool {
    return options.contains(key);
}
pub fn opt(key: S) S {
    const v = values(key);
    return if (v.len == 0) "" else v[v.len - 1];
}
pub fn flag(key: S) bool {
    return eq(opt(key), "true");
}
pub fn arg() S {
    return if (args.len > 0) args[0] else "";
}
pub fn is(name: S) bool {
    return eq(path, name);
}
pub fn read(limit: Io.Limit) !S {
    var buf: [4096]u8 = undefined;
    var r = Io.File.stdin().readerStreaming(io, &buf);
    if (limit != .unlimited and try Io.File.stdin().isTty(io)) return a.dupe(u8, try r.interface.takeDelimiter('\n') orelse "");
    return r.interface.allocRemaining(a, limit);
}
pub fn input(x: S) !S {
    return if (eq(x, "-")) std.mem.trimEnd(u8, try read(.unlimited), "\r\n") else x;
}
pub fn sure(what: S) !void {
    if (flag("yes")) return;
    if (!try Io.File.stdin().isTty(io)) return fail(2, "This deletes {s} for good. Add --yes to do it.", .{what});
    try note("Delete {s} for good? [y/N] ", .{what});
    const answer = trim(try read(.limited(4096)));
    if (!std.ascii.eqlIgnoreCase(answer, "y") and !std.ascii.eqlIgnoreCase(answer, "yes")) return fail(1, "Nothing was deleted.", .{});
}
fn choose(cmd: Command, word: S) !Command {
    const candidate = if (cmd.path.len == 0) word else cat(&.{ cmd.path, " ", word });
    for (commands) |item| if (eq(item.path, candidate)) return item;
    return fail(2, "There is no command \"boardie {s}\".", .{candidate});
}
fn option(cmd: Command, x: S, argv: []const [:0]const u8, index: *usize) !void {
    const long = x[1] == '-';
    const end = std.mem.findScalar(u8, x, '=') orelse x.len;
    const key = if (long) x[2..end] else x[1..2];
    var items = std.mem.tokenizeScalar(u8, cat(&.{ cmd.flags, " help:h? json?" }), ' ');
    while (items.next()) |raw| {
        const boolean = raw[raw.len - 1] == '?';
        var names = std.mem.splitScalar(u8, std.mem.trimEnd(u8, raw, "?"), ':');
        const name = names.next().?;
        if (!eq(key, if (long) name else names.next() orelse continue)) continue;
        var v: S = if (end < x.len and (long or end == 2)) x[end + 1 ..] else if (!long and x.len > 2 and !boolean) x[2..] else if (boolean) "true" else blk: {
            index.* += 1;
            if (index.* == argv.len) return fail(2, "--{s} needs a value.", .{name});
            break :blk argv[index.*];
        };
        if (boolean) {
            if (eq(v, "1") or std.ascii.eqlIgnoreCase(v, "true") or std.ascii.eqlIgnoreCase(v, "t")) v = "true" else if (eq(v, "0") or std.ascii.eqlIgnoreCase(v, "false") or std.ascii.eqlIgnoreCase(v, "f")) v = "false" else return fail(2, "--{s} takes true or false.", .{name});
            if (!long and end > 2) return fail(2, "Unknown flag {s}", .{x});
        }
        const entry = try options.getOrPut(a, name);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(a, v);
        return;
    }
    return fail(2, "Unknown flag {s}. See boardie {s} --help", .{ x, cmd.path });
}
fn require(keys: S) !void {
    var words = std.mem.tokenizeScalar(u8, keys, ' ');
    while (words.next()) |k| if (has(k)) return;
    return fail(2, "Give at least one of these flags: {s}", .{keys});
}
fn run(argv: []const [:0]const u8, validate: bool) !void {
    var cmd = commands[0];
    var rest: Strings = .empty;
    var literal = false;
    var help = false;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const x = argv[i];
        if (!literal and eq(x, "--")) {
            literal = true;
            continue;
        }
        if (!literal and x.len >= 2 and x[0] == '-') {
            try option(cmd, x, argv, &i);
            continue;
        }
        if (cmd.path.len == 0 and eq(x, "help")) {
            help = true;
            continue;
        }
        if (cmd.group) {
            cmd = try choose(cmd, x);
            continue;
        }
        try rest.append(a, x);
    }
    path = cmd.path;
    args = rest.items;
    json = flag("json");
    if (flag("version")) return line("{s}", .{version});
    if (validate and cmd.group and !flag("help")) return error.MissingCommand;
    if (help or flag("help") or cmd.group) return line("{s}", .{cmd.help});
    if (args.len < cmd.min or args.len > cmd.max) return fail(2, "Wrong number of arguments. See boardie {s} --help", .{path});
    for ([_]S{ "first after", "since remember", "read-only with-key", "stop for", "stop on", "description replace" }) |pair| {
        const split = std.mem.findScalar(u8, pair, ' ').?;
        if (has(pair[0..split]) and has(pair[split + 1 ..])) return fail(2, "These flags cannot be used together: {s}", .{pair});
    }
    if (is("card add") and !has("list")) return fail(2, "Give the list with --list.", .{});
    if (is("card edit")) {
        try require("title description replace assign due add-label remove-label");
        if (has("replace") != has("with")) return fail(2, "Use --replace and --with together, missing [{s}].", .{if (has("replace")) "with" else "replace"});
    }
    if (is("board edit")) try require("name code color");
    if (is("label edit")) try require("name color");
    if (is("view add")) try require("label person due");
    if (is("view edit")) try require("name label person due all-labels first after");
    if (is("list edit")) try require("name color limit show-last done");
    if (validate) return;
    if (std.mem.startsWith(u8, path, "completion ")) return completion.script(path["completion ".len..], !flag("no-descriptions"));
    board = first(opt("board"), env.get("BOARDIE_BOARD") orelse "");
    if (is("login") or is("logout") or is("status")) return auth.run();
    if (is("watch")) return @import("watch.zig").run();
    try auth.connect();
    try @import("actions.zig").run();
}

test {
    _ = completion;
    _ = @import("actions.zig");
    _ = @import("find.zig");
    _ = @import("watch.zig");
    _ = @import("auth.zig");
}

test "repeatable options, global JSON and literal names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    a = arena.allocator();
    options = .empty;
    try run(&.{ "--json", "board", "add", "--list", "Done", "--list=To do", "--", "-test" }, true);
    try std.testing.expect(json);
    try std.testing.expectEqualStrings("-test", arg());
    try std.testing.expectEqual(@as(usize, 2), values("list").len);
    try std.testing.expectEqualStrings("To do", opt("list"));
}

test "invalid or contradictory flags fail before connecting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    a = arena.allocator();
    const cases = [_][]const [:0]const u8{
        &.{ "login", "--read-only", "--with-key" },
        &.{ "card", "edit", "X", "--replace", "text" },
        &.{ "card", "move", "X", "--first", "--after", "Y" },
        &.{ "card", "working", "X", "--stop", "--for", "1m" },
        &.{ "card", "add", "X", "--lisst", "Y" },
        &.{ "card", "create", "X" },
        &.{ "list", "edit", "X" },
        &.{ "watch", "--remember", "seq", "--since", "3" },
    };
    for (cases) |words| {
        options = .empty;
        try std.testing.expectError(error.Refused, run(words, true));
        try std.testing.expectEqual(@as(u8, 2), code);
    }
}

test "untrusted card text cannot control the terminal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    a = arena.allocator();
    try std.testing.expectEqualStrings("é[31m\n\t", clean("é\x1b[31m\x7f\xc2\x9b\n\t"));
}
