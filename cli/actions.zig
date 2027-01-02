//! Command handlers for the public /api/v1 API.
const std = @import("std");
const c = @import("main.zig");
const api = @import("api.zig");
const find = @import("find.zig");
const show = @import("display.zig");
const S = c.S;
const V = c.V;
const eq = c.eq;
const cat = c.cat;
const str = c.str;
const arg = c.arg;
const opt = c.opt;
const is = c.is;
const ok = .{ .ok = true };

pub fn run() !void {
    if (is("archive")) {
        const path = if (c.has("type")) cat(&.{ "/archive?type=", api.escape(opt("type")) }) else "/archive";
        return show.archive(try api.get(path));
    }
    const space = std.mem.findScalar(u8, c.path, ' ') orelse return error.UnknownCommand;
    const kind = c.path[0..space];
    const verb = c.path[space + 1 ..];
    const resource: S = if (eq(kind, "file")) "attachments" else cat(&.{ kind, "s" });
    const main = eq(kind, "card") or eq(kind, "board") or eq(kind, "list");
    if (main and (eq(verb, "archive") or eq(verb, "restore") or eq(verb, "delete"))) {
        const archive = eq(verb, "archive");
        const f = if (archive) try find.live(kind, arg()) else try find.archived(kind, arg());
        const path = cat(&.{ "/", resource, "/", f.id });
        if (eq(verb, "delete")) {
            const suffix: S = if (eq(kind, "board")) ", with everything on it," else if (eq(kind, "list")) ", with its cards, also those that were archived earlier," else "";
            try c.sure(cat(&.{ kind, " ", f.name, suffix }));
            _ = try api.call(.DELETE, path, null);
            return c.say(ok, "Deleted {s} {s}", .{ kind, f.name });
        }
        _ = try api.call(.POST, cat(&.{ path, "/", verb }), null);
        return c.say(ok, "{s} {s} {s}", .{ if (archive) "Archived" else "Restored", kind, f.name });
    }
    if (eq(kind, "view")) return views();
    if (eq(verb, "delete")) {
        const id = try find.id(arg());
        try c.sure(cat(&.{ "this ", kind }));
        _ = try api.call(.DELETE, cat(&.{ "/", resource, "/", id }), null);
        return c.say(ok, "Deleted the {s}", .{kind});
    }
    if (eq(kind, "board")) return boards();
    if (eq(kind, "list")) return lists();
    if (eq(kind, "label")) return labels();
    if (eq(kind, "card")) return cards();
    if (eq(kind, "history")) return history();
    if (is("file get")) return api.download(try find.id(arg()));
    if (is("item add")) {
        const v = try api.post(cat(&.{ "/checklists/", try find.id(arg()), "/items" }), .{ .text = c.args[1] });
        return c.say(v, "Added item {s}\n{s}", .{ str(v, "text"), str(v, "id") });
    }
    if (eq(verb, "add")) {
        const card = try find.live("card", arg());
        const path = cat(&.{ "/cards/", card.id, "/", resource });
        const value = c.args[1];
        if (is("comment add")) {
            const v = try api.post(path, .{ .text = try c.input(value) });
            return c.say(v, "Added the comment\n{s}", .{str(v, "id")});
        }
        if (is("file add")) {
            const v = try api.upload(card.id, value);
            return c.say(v, "Attached {s}\n{s}", .{ str(v, "name"), str(v, "id") });
        }
        var body = c.object();
        if (is("link add")) {
            c.set(&body, "url", value);
            c.some(&body, "name", opt("name"));
        } else c.set(&body, "name", value);
        const v = try api.call(.POST, path, body);
        for (c.values("item")) |text| {
            const id = str(v, "id");
            _ = api.post(cat(&.{ "/checklists/", id, "/items" }), .{ .text = text }) catch |err| return c.fail(1, "The checklist {s} was added, but not the item \"{s}\": {s}", .{ id, text, if (err == error.Refused) c.message else c.why(err) });
        }
        return c.say(v, "Added {s} {s}\n{s}", .{ kind, str(v, "name"), str(v, "id") });
    }
    const id = try find.id(arg());
    var body = c.object();
    const action: S = if (is("checklist rename")) blk: {
        c.set(&body, "name", c.args[1]);
        break :blk "Renamed";
    } else if (eq(verb, "edit")) blk: {
        c.set(&body, "text", if (is("comment edit")) try c.input(c.args[1]) else c.args[1]);
        break :blk "Changed";
    } else blk: {
        c.put(&body, "done", .{ .bool = eq(verb, "check") });
        break :blk if (eq(verb, "check")) "Ticked" else "Unticked";
    };
    const v = try api.call(.PATCH, cat(&.{ "/", resource, "/", id }), body);
    try c.say(v, "{s} the {s}", .{ action, kind });
}

fn history() !void {
    if (is("history list")) {
        const card = try find.live("card", arg());
        const before = if (opt("before").len > 0) cat(&.{ "?before=", try find.id(opt("before")) }) else "";
        const all = try api.get(cat(&.{ "/cards/", card.id, "/history", before }));
        if (c.json) return c.print(all);
        const me = try api.me();
        for (c.list(all)) |h| try c.line("{s}  {s}  {s} {s}{s}", .{ str(h, "id"), show.when(str(h, "at")), show.actor(c.field(h, "actor"), me), str(h, "text"), if (c.yes(h, "hasPrevious")) " (has the earlier description)" else "" });
        return;
    }
    const base = cat(&.{ "/history/", try find.id(arg()) });
    if (is("history show")) {
        const v = try api.get(cat(&.{ base, "/description" }));
        return c.say(v, "{s}", .{str(v, "text")});
    }
    const v = try api.call(.POST, cat(&.{ base, "/restore" }), null);
    try c.say(v, "Brought back the earlier description of {s}", .{str(v, "title")});
}
fn boards() !void {
    if (is("board list")) return show.boards(try api.get("/boards"));
    if (is("board show")) {
        const b = try find.board(if (c.args.len > 0) arg() else c.board);
        var path = cat(&.{ "/boards/", b.id, "?include=", api.escape(c.join(c.values("with"), ",")), "&recent=", if (c.json) "false" else "true" });
        if (opt("view").len > 0) path = cat(&.{ path, "&view=", api.escape(opt("view")) });
        for (c.values("list")) |only| path = cat(&.{ path, "&list=", api.escape(only) });
        return show.board(try api.get(path));
    }
    var body = c.object();
    const add = is("board add");
    c.some(&body, "name", if (add) arg() else opt("name"));
    c.some(&body, "code", opt("code"));
    c.some(&body, "color", opt("color"));
    if (c.has("list")) c.put(&body, "lists", try c.parse(c.encode(c.values("list"))));
    const v = if (add) try api.call(.POST, "/boards", body) else try api.call(.PATCH, cat(&.{ "/boards/", (try find.board(arg())).id }), body);
    const code = str(v, "code");
    try c.say(v, "{s} board {s}\n{s}  {s}/b/{s}", .{ if (add) "Added" else "Changed", str(v, "name"), code, api.url, code });
}
fn place(body: *V, kind: S) !void {
    if (c.flag("first")) c.put(body, "first", .{ .bool = true });
    if (opt("after").len > 0) c.set(body, "after", (try find.live(kind, opt("after"))).id);
}
fn lists() !void {
    var body = c.object();
    if (is("list move")) {
        const l = try find.live("list", arg());
        c.board = c.first(l.board, c.board);
        try place(&body, "list");
        const v = try api.call(.POST, cat(&.{ "/lists/", l.id, "/move" }), body);
        return c.say(v, "Moved list {s}", .{str(v, "name")});
    }
    const add = is("list add");
    c.some(&body, "name", if (add) arg() else opt("name"));
    c.some(&body, "color", opt("color"));
    if (c.has("done")) c.put(&body, "done", .{ .bool = c.flag("done") });
    if (opt("limit").len > 0) {
        const n = std.fmt.parseInt(u63, opt("limit"), 10) catch return c.fail(2, "--limit takes a number, such as 3, or 0 for no limit.", .{});
        c.put(&body, "cardLimit", .{ .integer = n });
    }
    const last = opt("show-last");
    if (last.len > 0) {
        const days = std.mem.endsWith(u8, last, "d");
        const n = std.fmt.parseInt(u63, last[0 .. last.len - @as(usize, @intFromBool(days))], 10) catch return c.fail(2, "--show-last takes a number of cards, such as 20, or of days, such as 7d, or 0 for all.", .{});
        c.put(&body, "showLast", .{ .integer = n });
        c.put(&body, "showDays", .{ .bool = days });
    }
    if (add) {
        const b = try find.board(c.board);
        try place(&body, "list");
        const v = try api.call(.POST, cat(&.{ "/boards/", b.id, "/lists" }), body);
        return c.say(v, "Added list {s}\n{s}", .{ str(v, "name"), str(v, "id") });
    }
    const v = try api.call(.PATCH, cat(&.{ "/lists/", (try find.live("list", arg())).id }), body);
    return c.say(v, "Changed list {s}", .{str(v, "name")});
}

fn labels() !void {
    if (is("label list")) return show.labels(try api.get(cat(&.{ "/boards/", (try find.board(if (c.args.len > 0) arg() else c.board)).id, "/labels" })));
    const b = try find.board(c.board);
    const label = arg();
    const colon = std.mem.findScalar(u8, label, ':');
    const value: S = if (colon) |i| label[i + 1 ..] else "";
    var body = c.object();
    c.set(&body, "name", label[0 .. colon orelse label.len]);
    c.some(&body, "color", opt("color"));
    if (c.has("name")) c.set(&body, if (value.len > 0) "newValue" else "newName", opt("name"));
    if (c.has("name")) c.some(&body, "value", value);
    const v = try api.call(.PATCH, cat(&.{ "/boards/", b.id, "/labels" }), body);
    return c.say(v, "Changed the label {s}", .{label});
}

/// What was given, where an empty one takes out what was there.
fn these(body: *V, key: S, name: S) !void {
    if (!c.has(name)) return;
    var all: c.Strings = .empty;
    for (c.values(name)) |x| if (x.len > 0) try all.append(c.a, x);
    c.put(body, key, try c.parse(c.encode(all.items)));
}
fn views() !void {
    if (is("view list")) {
        const b = try find.board(if (c.args.len > 0) arg() else c.board);
        // It has how many cards are in each.
        for (c.list(try api.get("/boards"))) |x| if (eq(str(x, "id"), b.id) or std.ascii.eqlIgnoreCase(str(x, "code"), b.id)) return show.views(x);
        return c.fail(3, "{s} is archived, so its views don’t show.", .{b.name});
    }
    const b = try find.board(c.board);
    const all = cat(&.{ "/boards/", b.id, "/views" });
    const one = cat(&.{ all, "/", api.escape(arg()) });
    if (is("view delete")) {
        try c.sure(cat(&.{ "the view ", arg(), " for everyone on its board" }));
        _ = try api.call(.DELETE, one, null);
        return c.say(ok, "Deleted the view {s}", .{arg()});
    }
    const add = is("view add");
    var body = c.object();
    c.some(&body, "name", if (add) arg() else opt("name"));
    try these(&body, "labels", "label");
    try these(&body, "people", "person");
    try these(&body, "due", "due");
    c.some(&body, "text", opt("text"));
    if (c.has("all-labels")) c.put(&body, "allLabels", .{ .bool = c.flag("all-labels") });
    if (c.flag("first")) c.put(&body, "first", .{ .bool = true });
    c.some(&body, "after", opt("after"));
    const v = try api.call(if (add) .POST else .PATCH, if (add) all else one, body);
    return c.say(v, "{s} the view {s}", .{ if (add) "Added" else "Changed", str(v, "name") });
}

fn cards() !void {
    if (is("card find")) {
        var url: S = cat(&.{ "/cards?archived=", if (c.flag("archived")) "true" else "false" });
        if (c.args.len > 0) url = cat(&.{ url, "&text=", api.escape(arg()) });
        for ([_]S{ "label", "person", "due" }) |name| for (c.values(name)) |x| {
            url = cat(&.{ url, "&", name, "=", api.escape(x) });
        };
        if (std.mem.findScalar(u8, url, '&') == null) return c.fail(2, "Say what to find: some text, --label, --person, or --due.", .{});
        if (c.flag("all-labels")) url = cat(&.{ url, "&labels=all" });
        if (c.board.len > 0) url = cat(&.{ url, "&board=", (try find.board(c.board)).id });
        return show.matches(try api.get(url));
    }
    if (is("card assigned")) return show.assigned(try api.get(if (c.flag("person")) "/cards/assigned?person=true" else "/cards/assigned"));
    var body = c.object();
    if (is("card add")) {
        c.set(&body, "title", arg());
        c.some(&body, "description", try c.input(opt("description")));
        c.some(&body, "assignee", opt("assign"));
        c.some(&body, "due", opt("due"));
        if (c.has("label")) c.put(&body, "labels", try c.parse(c.encode(c.values("label"))));
        const l = try find.live("list", opt("list"));
        c.board = c.first(l.board, c.board);
        try place(&body, "card");
        const v = try api.call(.POST, cat(&.{ "/lists/", l.id, "/cards" }), body);
        const code = str(v, "code");
        return c.say(v, "Added card {s}\n{s}  {s}/b/{s}", .{ str(v, "title"), code, api.url, code });
    }
    const card = try find.live("card", arg());
    const path = cat(&.{ "/cards/", card.id });
    if (is("card show")) return show.card(try api.get(path));
    if (is("card edit")) {
        c.some(&body, "title", opt("title"));
        if (c.has("description")) c.set(&body, "description", try c.input(opt("description")));
        if (c.has("assign")) c.set(&body, "assignee", opt("assign"));
        if (c.has("due")) c.set(&body, "due", opt("due"));
        if (c.has("add-label")) c.put(&body, "addLabels", try c.parse(c.encode(c.values("add-label"))));
        if (c.has("remove-label")) c.put(&body, "removeLabels", try c.parse(c.encode(c.values("remove-label"))));
        if (c.has("replace")) c.put(&body, "replace", try c.parse(c.encode(.{.{ .old = opt("replace"), .new = opt("with") }})));
        const v = try api.call(.PATCH, path, body);
        return c.say(v, "Changed card {s}", .{str(v, "title")});
    }
    if (is("card working")) {
        const working = cat(&.{ path, "/working" });
        if (c.flag("stop")) {
            _ = try api.call(.DELETE, if (opt("on").len > 0) cat(&.{ working, "?on=", api.escape(opt("on")) }) else working, null);
            return c.say(ok, "Nobody sees any more that you are working on {s}", .{card.name});
        }
        c.set(&body, "on", c.first(opt("on"), "thinking"));
        if (c.has("for")) {
            const seconds = duration(opt("for")) catch return c.fail(2, "--for takes a duration, such as 20m.", .{});
            if (seconds != 0) c.put(&body, "seconds", .{ .integer = seconds });
        }
        _ = try api.call(.POST, working, body);
        if (eq(opt("on"), "card")) return c.say(ok, "Your face on {s} shows that you are working on it", .{card.name});
        return c.say(ok, "Whoever has {s} open sees that you are working on it", .{card.name});
    }
    if (opt("list").len == 0 and !c.flag("first") and opt("after").len == 0) return c.fail(2, "Say where, with --list, --first or --after.", .{});
    if (c.has("to") and opt("list").len == 0) return c.fail(2, "Say which list of that board, with --list.", .{});
    const original = c.field(try api.get(path), "card");
    const home = str(original, "boardId");
    const away = if (c.has("to")) (try find.board(opt("to"))).id else "";
    c.some(&body, "boardId", away);
    // The list and the card to put it after are where it goes, and the other cards where it comes from.
    c.board = c.first(away, home);
    const target = if (opt("list").len == 0) str(original, "listId") else (try find.live("list", opt("list"))).id;
    c.set(&body, "listId", target);
    try place(&body, "card");
    const text = try c.input(opt("comment"));
    c.board = home;
    if (c.args.len == 1 and text.len == 0) {
        const v = try api.call(.POST, cat(&.{ path, "/move" }), body);
        return c.say(v, "Moved card {s}", .{str(v, "title")});
    }
    var changes = std.json.Array.init(c.a);
    var previous: S = "";
    for (c.args, 0..) |ref, i| {
        const id = if (i == 0) card.id else (try find.live("card", ref)).id;
        var change = if (i == 0) body else c.object();
        c.set(&change, "cardId", id);
        c.set(&change, "listId", target);
        c.some(&change, "boardId", away);
        c.some(&change, "comment", text);
        c.some(&change, "after", previous);
        try changes.append(change);
        previous = id;
    }
    var payload = c.object();
    c.put(&payload, "cards", .{ .array = changes });
    const moved = try api.call(.PATCH, "/cards", payload);
    if (c.json) return c.print(moved);
    for (c.list(moved)) |v| try c.line("Moved card {s}", .{str(c.field(v, "card"), "title")});
}
fn duration(raw: S) !i64 {
    if (eq(raw, "0")) return 0;
    var s = raw;
    var sum: f64 = 0;
    while (s.len > 0) {
        const i = std.mem.findNone(u8, s, "0123456789.") orelse return error.BadDuration;
        const n = std.fmt.parseFloat(f64, s[0..i]) catch return error.BadDuration;
        s = s[i..];
        const len = std.mem.findAny(u8, s, "0123456789.") orelse s.len;
        const unit = s[0..len];
        s = s[len..];
        const scale: f64 = if (eq(unit, "h")) 3600 else if (eq(unit, "m")) 60 else if (eq(unit, "s")) 1 else if (eq(unit, "ms")) 0.001 else if (eq(unit, "us") or eq(unit, "µs")) 1e-6 else if (eq(unit, "ns")) 1e-9 else return error.BadDuration;
        sum += n * scale;
    }
    if (sum > 9e9 or raw.len == 0) return error.BadDuration;
    return @intFromFloat(sum);
}
test "working duration" {
    try std.testing.expectEqual(@as(i64, 1200), try duration("20m"));
    try std.testing.expectEqual(@as(i64, 90), try duration("1m30s"));
    try std.testing.expectError(error.BadDuration, duration("ten"));
}
