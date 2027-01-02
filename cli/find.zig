//! Resolve names, codes (including former codes), local links and IDs without guessing.
const std = @import("std");
const c = @import("main.zig");
const api = @import("api.zig");
const S = c.S;
const V = c.V;
const str = c.str;
const eq = c.eq;
const cat = c.cat;
fn match(x: S, y: S) bool {
    if (std.ascii.eqlIgnoreCase(x, y)) return true;
    const fold = @import("case.zig").fold;
    var left = (std.unicode.Utf8View.init(x) catch return false).iterator();
    var right = (std.unicode.Utf8View.init(y) catch return false).iterator();
    while (left.nextCodepoint()) |ch| if (fold(ch) != fold(right.nextCodepoint() orelse return false)) return false;
    return right.nextCodepoint() == null;
}
test "match by name across scripts" {
    try std.testing.expect(match("Été ΟΣ", "été ος"));
    try std.testing.expect(match("ДОМ", "дом"));
    try std.testing.expect(!match("one", "on"));
    try std.testing.expect(!match("İ", "i"));
}
pub const Found = struct {
    id: S,
    name: S,
    code: S = "",
    where: S = "",
    board: S = "",
    fn matches(f: Found, ref: S) bool {
        return match(c.trim(f.name), c.trim(ref)) or (f.code.len != 0 and match(f.code, c.trim(ref)));
    }
};
const Candidates = std.ArrayList(Found);
fn port(u: std.Uri) u16 {
    const p = u.port orelse return 0;
    return if ((p == 80 and eq(u.scheme, "http")) or (p == 443 and eq(u.scheme, "https"))) 0 else p;
}
fn sameHost(left: std.Uri, right: std.Uri) bool {
    var l: [512]u8 = undefined;
    var r: [512]u8 = undefined;
    const x = (left.host orelse return false).toRaw(&l) catch return false;
    const y = (right.host orelse return false).toRaw(&r) catch return false;
    return match(x, y) and port(left) == port(right);
}
test "a link works only on this Boardie, ignoring default ports" {
    const here = try std.Uri.parse("https://boardie.example.com");
    for ([_]S{ "https://boardie.example.com/b/WEB-2", "http://Boardie.example.com:80/b/WEB-2", "https://boardie.example.com:443/b/WEB-2" }) |s| try std.testing.expect(sameHost(try std.Uri.parse(s), here));
    try std.testing.expect(!sameHost(try std.Uri.parse("https://other.example.com/b/WEB-2"), here));
    try std.testing.expect(!sameHost(try std.Uri.parse("http://localhost:8091/b/WEB-2"), try std.Uri.parse("http://localhost:8090")));
    try std.testing.expect(!sameHost(try std.Uri.parse("http://nas:8090/b/WEB-2"), try std.Uri.parse("https://nas")));
}
pub fn uuid(ref: S) ?S {
    const x = if (ref.len == 45 and match(ref[0..9], "urn:uuid:")) ref[9..] else if (ref.len == 38 and ref[0] == '{' and ref[37] == '}') ref[1..37] else ref;
    if (x.len != 32 and x.len != 36) return null;
    var out: [36]u8 = undefined;
    var j: usize = 0;
    for (&out, 0..) |*ch, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            ch.* = '-';
            if (x.len == 36) {
                if (x[j] != '-') return null;
                j += 1;
            }
        } else {
            if (!std.ascii.isHex(x[j])) return null;
            ch.* = std.ascii.toLower(x[j]);
            j += 1;
        }
    }
    return c.a.dupe(u8, &out) catch @panic("out of memory");
}
pub fn id(ref: S) !S {
    return uuid(ref) orelse c.fail(2, "\"{s}\" isn't an ID. \"boardie card show\" prints the IDs.", .{ref});
}
fn boardCode(x: S) bool {
    if (x.len < 2 or x.len > 10 or !std.ascii.isAlphabetic(x[0])) return false;
    for (x) |ch| if (!std.ascii.isAlphanumeric(ch)) return false;
    return true;
}
fn cardCode(x: S) bool {
    const hyphen = std.mem.findScalar(u8, x, '-') orelse return false;
    const number = x[hyphen + 1 ..];
    if (!boardCode(x[0..hyphen]) or number.len == 0 or number.len > 9 or number[0] == '0') return false;
    for (number) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}
fn direct(kind: S, ref: S) !?Found {
    if (uuid(ref)) |key| return .{ .id = key, .name = ref };
    const uri = std.Uri.parse(ref) catch return null;
    if (uri.host == null) return null;
    const path = try uri.path.toRawMaybeAlloc(c.a);
    const at = std.mem.find(u8, path, "/b/") orelse return null;
    const rest = std.mem.trimEnd(u8, path[at + 3 ..], "/");
    // A view comes after the code of its board.
    const code = if (eq(kind, "board")) rest[0 .. std.mem.findScalar(u8, rest, '/') orelse rest.len] else rest;
    if (!(eq(kind, "board") and boardCode(code)) and !(eq(kind, "card") and cardCode(code))) return null;
    if (!sameHost(uri, try std.Uri.parse(api.url))) return c.fail(2, "That link leads to another address, and this command works on {s}. If both are the same Boardie, use the code {s} instead of the link.", .{ api.url, code });
    return .{ .id = code, .name = ref };
}
pub fn pick(kind: S, ref: S, all: []const Found) !Found {
    var matches: Candidates = .empty;
    for (all) |f| if (f.matches(ref)) try matches.append(c.a, f);
    if (matches.items.len == 1) return matches.items[0];
    const none = matches.items.len == 0;
    var text = c.fmt("{s} {s} {s} \"{s}\".{s}", .{ if (none) "There is no" else "More than one", kind, if (none) "called" else "is called", ref, if (none) if (all.len > 0 and all.len <= 20) " There is:" else "" else " Use the one you mean:" });
    const choices = if (none and all.len <= 20) all else matches.items;
    for (choices) |f| text = cat(&.{ text, "\n  ", c.first(f.code, f.id), "  ", f.name, if (f.where.len > 0) cat(&.{ " (", f.where, ")" }) else "" });
    return c.fail(3, "{s}", .{text});
}
fn found(v: V) Found {
    return .{ .id = str(v, "id"), .name = c.first(str(v, "name"), str(v, "title")), .code = str(v, "code"), .board = str(v, "boardId") };
}
pub fn board(ref: S) !Found {
    if (try direct("board", ref)) |f| return f;
    if (ref.len == 0) return c.fail(2, "Say which board, with --board or BOARDIE_BOARD.", .{});
    var all: Candidates = .empty;
    var known = false;
    for (c.list(try api.get("/boards"))) |b| {
        try all.append(c.a, found(b));
        known = known or found(b).matches(ref);
    }
    if (!known and boardCode(ref)) {
        if (api.get(cat(&.{ "/boards/", ref }))) |v| return found(c.field(v, "board")) else |_| {}
    }
    return pick("board", ref, all.items);
}
pub fn listName(view: V, key: S) S {
    for (c.rows(view, "lists")) |l| if (eq(str(l, "id"), key)) return str(l, "name");
    return "";
}
pub fn allOnBoards(kind: S) ![]const Found {
    var ids: c.Strings = .empty;
    if (c.board.len > 0) {
        try ids.append(c.a, (try board(c.board)).id);
    } else {
        for (c.list(try api.get("/boards"))) |b| try ids.append(c.a, str(b, "id"));
    }
    var all: Candidates = .empty;
    for (ids.items) |key| {
        const v = try api.get(cat(&.{ "/boards/", key }));
        const b = c.field(v, "board");
        for (c.rows(v, cat(&.{ kind, "s" }))) |x| {
            var f = found(x);
            f.board = str(b, "id");
            f.where = cat(&.{ "on ", str(b, "name") });
            if (eq(kind, "card")) f.where = cat(&.{ "in ", listName(v, str(x, "listId")), " ", f.where });
            try all.append(c.a, f);
        }
    }
    return all.items;
}
pub fn live(kind: S, ref: S) !Found {
    if (eq(kind, "board")) return board(ref);
    if (try direct(kind, ref)) |f| return f;
    if (eq(kind, "card") and cardCode(ref)) {
        if (api.get(cat(&.{ "/cards/", ref }))) |v| return found(c.field(v, "card")) else |_| {}
    }
    return pick(kind, ref, try allOnBoards(kind));
}
pub fn archived(kind: S, ref: S) !Found {
    if (try direct(kind, ref)) |f| return f;
    var all: Candidates = .empty;
    var before: S = "";
    while (true) {
        const page = c.list(try api.get(cat(&.{ "/archive?type=", kind, before })));
        for (page) |x| {
            var f = found(x);
            if (!eq(kind, "board")) f.where = cat(&.{ "on ", str(x, "boardName") });
            try all.append(c.a, f);
        }
        if (page.len < 50) break;
        before = cat(&.{ "&before=", api.escape(str(page[page.len - 1], "archivedAt")) });
    }
    return pick(cat(&.{ "archived ", kind }), ref, all.items);
}
