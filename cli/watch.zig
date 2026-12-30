//! Follow the event stream. Keep the cursor behind any changes waiting for quiet.
const std = @import("std");
const Io = std.Io;
const c = @import("main.zig");
const api = @import("api.zig");
const auth = @import("auth.zig");
const find = @import("find.zig");
const show = @import("display.zig");
const time = @import("time.zig");
const S = c.S;
const V = c.V;
const eq = c.eq;
const str = c.str;
const field = c.field;
const cat = c.cat;
const opt = c.opt;
const Map = std.StringHashMapUnmanaged(S);
const Strings = c.Strings;
const valid = "board.created board.updated board.archived board.restored board.deleted list.created list.updated list.moved list.archived list.restored list.deleted card.created card.updated card.moved card.assigned card.archived card.restored card.deleted checklist.created checklist.updated checklist.deleted item.created item.updated item.deleted link.created link.deleted comment.created comment.updated comment.deleted attachment.created attachment.deleted";
fn contains(all: []const S, id: S) bool {
    for (all) |x| if (eq(x, id)) return true;
    return false;
}
fn ms() i64 {
    return Io.Clock.awake.now(c.io).toMilliseconds();
}
const Trail = struct { from: S, to: S, at: i64 };
const Held = struct { event: V, raw: S, only: bool, into: S, out: S, origin: S };
const Writer = struct { card: [36]u8, person: [36]u8 };
const Watch = struct {
    persistent: std.mem.Allocator,
    connection: std.mem.Allocator = undefined,
    after: i64 = -1,
    saved: i64 = -1,
    before: i64 = -1,
    quiet: i64 = 0,
    due: i64 = 0,
    started: bool = false,
    lost: bool = false,
    received: bool = false,
    board: S = "",
    me: S = "",
    types: Strings = .empty,
    into: Strings = .empty,
    out: Strings = .empty,
    names: Map = .empty,
    writing: std.AutoHashMapUnmanaged(Writer, void) = .empty,
    held: std.ArrayList(Held) = .empty,
    trails: std.StringHashMapUnmanaged(Trail) = .empty,

    fn options(w: *Watch) !void {
        for (c.values("only")) |value| {
            var words = std.mem.splitScalar(u8, value, ',');
            while (words.next()) |word| {
                const types = [_]S{ "boards", "lists", "cards", "comments", "links", "files", "checklists" };
                if (contains(&types, word)) {
                    if (eq(word, "checklists")) try w.types.append(c.a, "item");
                    try w.types.append(c.a, if (eq(word, "files")) "attachment" else word[0 .. word.len - 1]);
                } else {
                    var allowed = std.mem.tokenizeScalar(u8, valid, ' ');
                    while (allowed.next()) |key| {
                        if (eq(key, word)) break;
                    } else return c.fail(2, "--only takes boards, lists, cards, links, checklists, comments, files, or a type such as comment.created, not \"{s}\".", .{word});
                    try w.types.append(c.a, word);
                }
            }
        }
        const by = opt("by");
        if (by.len > 0 and !eq(by, "agents") and !eq(by, "people")) return c.fail(2, "--by takes people or agents, not \"{s}\".", .{by});
        if (c.has("since")) w.after = std.fmt.parseInt(u63, opt("since"), 10) catch return c.fail(2, "--since takes the number of a change, such as 812.", .{});
        if (c.has("quiet")) {
            const seconds = std.fmt.parseInt(u32, opt("quiet"), 10) catch 0;
            if (seconds == 0) return c.fail(2, "--quiet takes a number of seconds, such as 15.", .{});
            w.quiet = @as(i64, seconds) * 1000;
        }
        if (c.has("remember")) {
            const file = opt("remember");
            if (file.len == 0) return c.fail(2, "--remember takes the name of a file.", .{});
            const raw = Io.Dir.cwd().readFileAlloc(c.io, file, c.a, .limited(4096)) catch |err| switch (err) {
                error.FileNotFound => return,
                else => return c.fail(1, "{s} can't be read: {s}.", .{ file, c.why(err) }),
            };
            w.after = std.fmt.parseInt(u63, c.trim(raw), 10) catch return c.fail(2, "{s} has something else in it than the number of a change. Use another file.", .{file});
            w.saved = w.after;
        }
    }
    fn remember(w: *Watch) !void {
        if (!c.has("remember") or w.after == w.saved or w.held.items.len > 0) return;
        auth.replace(opt("remember"), c.fmt("{d}\n", .{w.after})) catch |err| {
            c.fail(1, "{s} can't be written: {s}.", .{ opt("remember"), c.why(err) }) catch {};
            return error.CursorWriteFailed;
        };
        w.saved = w.after;
    }
    fn shown(w: *Watch) !void {
        try w.remember();
        if (c.flag("once")) return error.Done;
    }
    fn lookup(w: *Watch) !void {
        const ref = c.first(c.arg(), c.env.get("BOARDIE_BOARD") orelse "");
        if (ref.len == 0) {
            for (c.list(try api.get("/boards"))) |b| try w.names.put(w.connection, str(b, "id"), str(b, "name"));
        } else if (w.board.len == 0) w.board = try w.persistent.dupe(u8, (try find.board(ref)).id);
        if (w.me.len == 0) w.me = try w.persistent.dupe(u8, try api.me());
        if ((c.has("into") or c.has("out-of")) and w.into.items.len + w.out.items.len == 0) {
            c.board = w.board;
            const lists = try find.allOnBoards("list");
            for ([_]S{ "into", "out-of" }, [_]*Strings{ &w.into, &w.out }) |key, ids| {
                for (c.values(key)) |x| {
                    const id = find.uuid(x) orelse x;
                    for (lists) |l| {
                        if (eq(l.id, id)) {
                            try ids.append(w.persistent, try w.persistent.dupe(u8, id));
                            break;
                        }
                    } else try ids.append(w.persistent, try w.persistent.dupe(u8, (try find.pick("list", x, lists)).id));
                }
            }
        }
    }
    fn tell(w: *Watch, e: V, raw: S) !void {
        if (c.json) return c.line("{s}", .{raw});
        var pieces: Strings = .empty;
        for (c.rows(e, "did")) |s| if (s == .string) try pieces.append(c.a, s.string);
        var did = c.join(pieces.items, ", ");
        const kind = str(e, "type");
        if (did.len == 0) {
            if (std.mem.findScalar(u8, kind, '.')) |at| did = cat(&.{ kind[at + 1 ..], " this ", kind[0..at] });
        }
        if (field(e, "from") == .object) did = cat(&.{ did, ", from ", str(field(e, "from"), "name") });
        if (str(e, "excerpt").len > 0) did = cat(&.{ did, ": ", str(e, "excerpt") });
        const about = if (str(e, "cardId").len > 0) cat(&.{ str(e, "code"), " ", str(e, "title") }) else w.names.get(str(e, "boardId")) orelse "";
        const msg = c.fmt("{d}  {s}  {s}{s}{s} {s}", .{ c.num(e, "seq"), show.when(str(e, "at")), about, if (about.len > 0) "  " else "", c.first(show.actor(field(e, "actor"), w.me), "Someone"), did });
        try c.line("{s}", .{try std.mem.replaceOwned(u8, c.a, msg, "\n", " ")});
    }
    fn waiting(w: *Watch) bool {
        if (eq(opt("by"), "agents")) return false;
        for (w.held.items) |h| {
            var it = w.writing.keyIterator();
            while (it.next()) |key| if (eq(&key.card, str(h.event, "cardId"))) return true;
        }
        return false;
    }
    fn release(w: *Watch) !void {
        const items = w.held.items;
        w.held = .empty;
        w.due = 0;
        defer w.trails = .empty;
        var kept: Strings = .empty;
        // Only the last arrival and first departure matter, and a return to
        // the original list cancels both. --only always keeps a matching event.
        for (items, 0..) |h, i| {
            const card = str(h.event, "cardId");
            const final = if (w.trails.get(card)) |trail| trail.to else "";
            var came = h.into.len > 0 and !eq(h.origin, h.into) and eq(final, h.into);
            var left = h.out.len > 0 and eq(h.origin, h.out) and !eq(final, h.out);
            if (came) for (items[i + 1 ..]) |other| {
                if (eq(card, str(other.event, "cardId")) and eq(h.into, other.into) and !eq(other.origin, h.into)) {
                    came = false;
                    break;
                }
            };
            if (left) for (items[0..i]) |other| {
                if (eq(card, str(other.event, "cardId")) and eq(h.out, other.out) and eq(other.origin, h.out)) {
                    left = false;
                    break;
                }
            };
            if (!came and !left and !h.only) continue;
            try kept.append(c.a, h.raw);
            if (!c.json) try w.tell(h.event, h.raw);
        }
        if (kept.items.len == 0) return;
        if (c.json) try c.line("{{\"type\":\"changes\",\"seq\":{d},\"events\":[{s}]}}", .{ w.after, c.join(kept.items, ",") });
        try w.shown();
    }
    fn change(w: *Watch, e: V, raw: S) !void {
        w.after = c.num(e, "seq");
        if (w.board.len == 0) for (c.rows(e, "changes")) |ch| {
            if (eq(str(ch, "kind"), "board") and field(ch, "value") == .object) {
                try w.names.put(w.connection, try w.connection.dupe(u8, str(ch, "id")), try w.connection.dupe(u8, str(field(ch, "value"), "name")));
            }
        };
        const kind = str(e, "type");
        const list = str(e, "listId");
        const card = str(e, "cardId");
        const by = opt("by");
        const counts = str(e, "boardId").len > 0 and field(e, "seen") == .null and (by.len == 0 or eq(by, "agents") == c.yes(field(e, "actor"), "automated"));
        const only = counts and ((w.types.items.len + w.into.items.len + w.out.items.len == 0) or contains(w.types.items, kind) or contains(w.types.items, std.mem.sliceTo(kind, '.')));
        var from: S = "";
        var to: S = "";
        if (eq(kind, "card.created") or eq(kind, "card.restored")) to = list else if (eq(kind, "card.archived")) from = list else if (eq(kind, "card.moved") and field(e, "from") == .object) {
            from = str(field(e, "from"), "id");
            to = list;
        }
        const into = if (counts and contains(w.into.items, to)) to else "";
        const out = if (counts and contains(w.out.items, from)) from else "";
        const matches = only or into.len > 0 or out.len > 0;
        if (w.quiet == 0) {
            if (matches) {
                try w.tell(e, raw);
                try w.shown();
            }
        } else {
            const at = time.milliseconds(str(e, "at"));
            var origin = from;
            if (from.len > 0 or to.len > 0) {
                if (w.trails.get(card)) |past| {
                    if (at - past.at <= w.quiet) origin = past.from;
                }
                try w.trails.put(c.a, card, .{ .from = origin, .to = to, .at = at });
            }
            var more = matches or (counts and (contains(w.into.items, from) or contains(w.out.items, to)));
            if (counts and card.len > 0) for (w.held.items) |h| {
                if (eq(str(h.event, "cardId"), card)) {
                    more = true;
                    break;
                }
            };
            if (matches) try w.held.append(c.a, .{ .event = e, .raw = raw, .only = only, .into = into, .out = out, .origin = origin });
            if (w.after > w.before) {
                if (more) w.due = @max(w.due, ms() + w.quiet);
            } else {
                const elapsed = Io.Clock.real.now(c.io).toMilliseconds() - at;
                const wait = if (more) @max(1000, @min(w.quiet, w.quiet - elapsed)) else 1000;
                w.due = @max(w.due, ms() + wait);
            }
        }
        if (w.board.len > 0 and eq(kind, "board.deleted")) return c.fail(3, "The board was deleted.", .{});
        if (w.board.len > 0 and eq(kind, "board.removed")) return c.fail(3, "The board isn’t shared with you any more.", .{});
        if (eq(kind, "list.deleted") and (contains(w.into.items, list) or contains(w.out.items, list))) return c.fail(3, "A list that you follow was deleted.", .{});
    }
    fn handle(w: *Watch, name: S, raw: S) !void {
        if (name.len == 0) return;
        const e = try c.parse(raw);
        w.received = true;
        if (eq(name, "ping")) {
            if (w.after < 0) w.after = c.num(e, "seq");
            if (!w.started) {
                w.started = true;
                try c.note("Watching for changes after {d}. Stop with Ctrl+C.\n", .{w.after});
            } else if (w.lost) try c.note("Connected again.\n", .{});
            w.lost = false;
            if (w.before < 0) {
                w.before = c.num(e, "seq");
                w.due = @max(w.due, ms() + 1000);
            }
            return w.remember();
        }
        if (eq(name, "working")) {
            const who = field(e, "who");
            if (c.yes(who, "automated")) return;
            const card = str(e, "cardId");
            const person = str(who, "personId");
            if (card.len != 36 or person.len != 36) return;
            const key = Writer{ .card = card[0..36].*, .person = person[0..36].* };
            if (str(e, "on").len == 0) {
                _ = w.writing.remove(key);
            } else try w.writing.put(w.persistent, key, {});
        }
        if (eq(name, "change")) return w.change(e, raw);
        if (eq(name, "reset")) {
            try w.release();
            w.after = c.num(e, "seq");
            if (c.json) try c.line("{{\"seq\":{d},\"type\":\"reset\"}}", .{w.after}) else try c.line("{d}  Some changes before this one are no longer kept. Look at the board again.", .{w.after});
            try w.shown();
        }
    }
    fn follow(w: *Watch, arena: *std.heap.ArenaAllocator) !void {
        try auth.connect();
        try w.lookup();
        var path: S = "/api/v1/events?";
        if (w.board.len > 0) path = cat(&.{ path, "board=", w.board, "&" });
        if (w.after >= 0) path = c.fmt("{s}after={d}", .{ path, w.after });
        var req: std.http.Client.Request = undefined;
        var res = try api.ask(&req, .GET, path, "", null, null);
        defer req.deinit();
        if (!std.mem.startsWith(u8, res.head.content_type orelse "", "text/event-stream")) return c.fail(1, "{s} didn't answer like Boardie does. Check the address.", .{api.url});
        var buf: [8192]u8 = undefined;
        const reader = res.reader(&buf);
        w.before = -1;
        w.writing.clearRetainingCapacity();
        const original = c.a;
        c.a = arena.allocator();
        defer c.a = original;
        while (true) {
            if (w.held.items.len == 0 and w.due <= ms()) {
                w.trails = .empty;
                _ = arena.reset(.retain_capacity);
            }
            var ready: Io.Event = .unset;
            var next = try c.io.concurrent(read, .{ reader, &ready });
            defer _ = next.cancel(c.io) catch {};
            const end = ms() + 45000;
            while (!ready.isSet()) {
                var until = end;
                if (w.held.items.len > 0 and w.before >= 0 and !w.waiting()) until = @min(end, w.due);
                ready.waitTimeout(c.io, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(@max(0, until - ms())) } }) catch |err| switch (err) {
                    error.Timeout => {
                        if (ms() >= end) return error.Silent;
                        try w.release();
                    },
                    else => return err,
                };
            }
            const message = try next.await(c.io);
            defer message.deinit();
            try w.handle(message.name, try c.a.dupe(u8, message.data));
        }
    }
};
const Message = struct {
    name: S = "",
    data: S = "",
    fn deinit(m: Message) void {
        std.heap.page_allocator.free(m.name);
        std.heap.page_allocator.free(m.data);
    }
};
fn read(reader: *Io.Reader, ready: *Io.Event) anyerror!Message {
    defer ready.set(c.io);
    const a = std.heap.page_allocator;
    var m = Message{};
    errdefer m.deinit();
    while (true) {
        var buf = Io.Writer.Allocating.init(a);
        defer buf.deinit();
        _ = try reader.streamDelimiter(&buf.writer, '\n');
        reader.toss(1);
        const s = std.mem.trimEnd(u8, buf.written(), "\r");
        if (s.len == 0) return m;
        if (std.mem.startsWith(u8, s, "event: ")) {
            const fresh = try a.dupe(u8, s[7..]);
            a.free(m.name);
            m.name = fresh;
        }
        if (std.mem.startsWith(u8, s, "data: ")) {
            const fresh = try a.dupe(u8, s[6..]);
            a.free(m.data);
            m.data = fresh;
        }
    }
}
pub fn run() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var w = Watch{ .persistent = c.a };
    try w.options();
    var wait: i64 = 1000;
    while (true) {
        // A watch can reconnect for days. Free each login and board lookup
        // on disconnect, keeping only filter IDs and the pending events.
        var connection = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer connection.deinit();
        w.connection = connection.allocator();
        w.names = .empty;
        api.moved = .{};
        c.a = w.connection;
        defer c.a = w.persistent;
        w.received = false;
        w.follow(&arena) catch |err| {
            if (err == error.Done) return;
            if (err == error.CursorWriteFailed or err == error.WriteFailed or (err == error.Refused and c.code != 1)) {
                w.release() catch |e| if (e == error.Done) return else return e;
                if (err == error.WriteFailed) return err;
                c.message = try w.persistent.dupe(u8, c.message);
                return error.Refused;
            }
            if (!w.lost and err != error.EndOfStream) {
                w.lost = true;
                try c.note("{s}\nTrying again until it works.\n", .{if (err == error.Refused) c.message else c.fmt("{s}: {s}.", .{ api.url, c.why(err) })});
            }
        };
        if (w.received) wait = 1000;
        try Io.sleep(c.io, .fromMilliseconds(wait), .awake);
        wait = @min(30000, wait * 2);
    }
}
