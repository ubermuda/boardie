//! What the API sends and takes. The names are those in the JSON.
const std = @import("std");

pub const Id = []const u8;

/// Microseconds since 1970, as in the database.
pub const Time = struct {
    us: i64,

    /// Reads a time such as 2026-01-02T03:04:05.678Z, or with +01:00 at the end.
    pub fn parse(s: []const u8) ?Time {
        if (s.len < 20 or s[4] != '-' or s[7] != '-' or (s[10] != 'T' and s[10] != 't') or s[13] != ':' or s[16] != ':') return null;
        const y = number(s[0..4]) orelse return null;
        const mo = number(s[5..7]) orelse return null;
        const d = number(s[8..10]) orelse return null;
        const h, const mi, const sec = .{ number(s[11..13]) orelse return null, number(s[14..16]) orelse return null, number(s[17..19]) orelse return null };
        if (y == 0 or mo < 1 or mo > 12 or d < 1 or d > std.time.epoch.getDaysInMonth(@intCast(y), @fromBackingInt(@as(u4, @intCast(mo)))) or h > 23 or mi > 59 or sec > 59) return null;
        var rest = s[19..];
        var micros: i64 = 0;
        if (rest[0] == '.') {
            var i: usize = 1;
            var unit: i64 = 100_000;
            while (i < rest.len and std.ascii.isDigit(rest[i])) : (i += 1) {
                micros += (rest[i] - '0') * unit;
                unit = @divFloor(unit, 10);
            }
            if (i == 1) return null;
            rest = rest[i..];
        }
        var offset: i64 = 0;
        if (rest.len == 6 and (rest[0] == '+' or rest[0] == '-') and rest[3] == ':') {
            offset = ((number(rest[1..3]) orelse return null) * 60 + (number(rest[4..6]) orelse return null)) * @as(i64, if (rest[0] == '-') -60 else 60);
        } else if (rest.len != 1 or (rest[0] != 'Z' and rest[0] != 'z')) return null;
        // Days since 1970, with years that start in March.
        const year = if (mo <= 2) y - 1 else y;
        const days = 365 * year + @divFloor(year, 4) - @divFloor(year, 100) + @divFloor(year, 400) + @divFloor(153 * @mod(mo + 9, 12) + 2, 5) + d - 719_469;
        return .{ .us = (days * 86_400 + h * 3600 + mi * 60 + sec - offset) * 1_000_000 + micros };
    }

    fn number(s: []const u8) ?i64 {
        for (s) |c| if (!std.ascii.isDigit(c)) return null;
        return std.fmt.parseInt(i64, s, 10) catch null;
    }

    pub fn jsonStringify(t: Time, w: anytype) !void {
        var b: [27]u8 = undefined;
        try w.write(t.text(&b));
    }

    /// As Go writes it: without zeros at the end of the fraction.
    pub fn text(t: Time, b: *[27]u8) []const u8 {
        const secs = @max(0, @divFloor(t.us, 1_000_000)); // nothing here is older than 1970
        const micros = @mod(t.us, 1_000_000);
        const day: std.time.epoch.EpochDay = .{ .day = @intCast(@divFloor(secs, 86_400)) };
        const rest = @mod(secs, 86_400);
        const y = day.calculateYearDay();
        const m = y.calculateMonthDay();
        b.* = "0000-00-00T00:00:00.000000Z".*;
        put(b[0..4], y.year);
        put(b[5..7], m.month.numeric());
        put(b[8..10], m.day_index + 1);
        put(b[11..13], @divFloor(rest, 3600));
        put(b[14..16], @mod(@divFloor(rest, 60), 60));
        put(b[17..19], @mod(rest, 60));
        put(b[20..26], micros);
        var end: usize = 26;
        while (end > 20 and b[end - 1] == '0') end -= 1;
        if (end == 20) end = 19;
        b[end] = 'Z';
        return b[0 .. end + 1];
    }

    fn put(b: []u8, value: i64) void {
        var v: u64 = @intCast(value);
        var i = b.len;
        while (i > 0) {
            i -= 1;
            b[i] = '0' + @as(u8, @intCast(v % 10));
            v /= 10;
        }
    }
};

/// JSON that is ready.
pub const Raw = struct {
    text: []const u8,

    pub fn jsonStringify(r: Raw, w: anytype) !void {
        try w.print("{s}", .{r.text});
    }
};

// The order of the fields is the order of the columns in store.zig.

pub const Board = struct {
    id: Id,
    code: []const u8,
    name: []const u8,
    color: []const u8,
    createdAt: Time,
    archivedAt: ?Time = null,
    /// What the front of a card shows, in this order. A minus hides it.
    cardFront: []const u8 = "-description checklist comments -attachments due",
    /// How many days ahead a due date is soon.
    dueSoon: i64 = 7,
    /// The color of each label, by its name.
    labels: Raw = .{ .text = "[]" },
    /// Where labels are on the front of a card.
    labelPlace: []const u8 = "under",
    /// What people saved to filter it by, in their order.
    views: Raw = .{ .text = "[]" },
};

/// What a board is filtered by, under a name. slug is what its address ends with, after that of the board.
/// people has IDs, me for whoever is looking, and nobody. cardsPerList is only there in a list of boards.
pub const View = struct { id: Id, name: []const u8, slug: []const u8, labels: []const []const u8 = &.{}, allLabels: bool = false, people: []const []const u8 = &.{}, due: []const Due = &.{}, text: []const u8 = "", cardsPerList: ?[]const i64 = null };
pub const Due = enum { late, soon };

pub const LabelColors = struct { name: []const u8, color: LabelColor };
/// A label that is on the cards of a board. cards says how many, without those in the archive.
pub const LabelInUse = struct { name: []const u8, color: LabelColor, cards: i64, values: []const []const u8 };
/// Another name for a label, or for one of its values, on every card that has it.
pub const Relabel = struct { name: []const u8, newName: []const u8, value: ?[]const u8 = null, newValue: ?[]const u8 = null };

/// What a person may do on a board, from least to most.
pub const Role = enum {
    read,
    write,
    admin,

    pub fn includes(role: Role, other: Role) bool {
        return @backingInt(role) >= @backingInt(other);
    }
};

/// How a person appears to the others.
pub const PersonRef = struct { id: Id, name: []const u8, color: []const u8, picture: ?[]const u8 = null };

/// Somebody on a board. invited is true or left out.
pub const Member = struct { id: Id, name: []const u8, color: []const u8, picture: ?[]const u8 = null, role: Role, invited: ?bool = null };

/// place is where the person put it among theirs, from 1. It is left out when they haven't.
pub const BoardSummary = struct { id: Id, code: []const u8, name: []const u8, color: []const u8, createdAt: Time, role: Role, people: []const Member, cardsPerList: Raw, place: ?i64 = null, dueSoon: i64, views: []const View };

pub const List = struct { id: Id, boardId: Id, name: []const u8, color: []const u8, cardLimit: i64, showLast: i64 = 0, showDays: bool = false, done: bool = false, collapsed: bool, position: []const u8, archivedAt: ?Time = null };

pub const Card = struct {
    id: Id,
    code: []const u8,
    boardId: Id,
    listId: Id,
    title: []const u8,
    position: []const u8,
    hasDescription: bool,
    itemsDone: i64 = 0,
    itemsTotal: i64 = 0,
    comments: i64 = 0,
    attachments: i64 = 0,
    /// Somebody on its board, or an agent or script.
    assignee: ?ActorRef = null,
    createdAt: Time,
    /// When it came into its list.
    inListSince: Time,
    /// When it came to whoever has it.
    assignedAt: ?Time = null,
    archivedAt: ?Time = null,
    /// A day, such as 2027-01-15.
    due: ?[]const u8 = null,
    /// Such as ["bug","milestone:beta"], or nothing for none.
    labels: ?Raw = null,
};

pub const Description = struct { cardId: Id, text: []const u8 };
pub const Checklist = struct { id: Id, cardId: Id, name: []const u8, position: []const u8 };
pub const Item = struct { id: Id, checklistId: Id, cardId: Id, text: []const u8, done: bool, position: []const u8 };
/// Where to read more, such as a discussion or a pull request.
pub const Link = struct { id: Id, cardId: Id, url: []const u8, name: []const u8, createdAt: Time };
pub const ActorRef = struct {
    name: []const u8,
    automated: bool,
    /// The person, or whose agent or script it is.
    personId: ?Id = null,
    /// The name of whoever an agent or script belongs to.
    @"for": ?[]const u8 = null,
    agentId: ?Id = null,
    color: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    picture: ?[]const u8 = null,

    pub fn is(a: ActorRef, person: Id) bool {
        return std.mem.eql(u8, a.personId orelse "", person);
    }

    /// A person, from what is known about them.
    pub fn of(p: anytype) ActorRef {
        return .{ .name = p.name, .automated = false, .personId = p.id, .color = p.color, .picture = p.picture };
    }

    pub fn ofAgent(g: Agent, whose: PersonRef) ActorRef {
        return .{ .name = g.name, .automated = true, .personId = whose.id, .@"for" = whose.name, .agentId = g.id, .color = g.color, .icon = g.icon };
    }

    /// The ID of the agent or script, or of the person.
    pub fn key(a: ActorRef) Id {
        return a.agentId orelse a.personId orelse "";
    }

    /// Whether both are the same person, agent, or script.
    pub fn same(a: ActorRef, b: ActorRef) bool {
        return std.mem.eql(u8, a.key(), b.key());
    }

    /// The name that somebody reads: agents and scripts of other people come with the name of whoever
    /// they belong to.
    pub fn to(a: ActorRef, gpa: std.mem.Allocator, person: Id) std.mem.Allocator.Error![]const u8 {
        const whose = a.@"for" orelse return a.name;
        return if (a.is(person)) a.name else std.mem.concat(gpa, u8, &.{ a.name, " for ", whose });
    }
};
pub const Comment = struct { id: Id, cardId: Id, author: ActorRef, text: []const u8, createdAt: Time, editedAt: ?Time = null };
/// hasPrevious is true or left out.
pub const HistoryEntry = struct { id: Id, cardId: Id, actor: ActorRef, text: []const u8, at: Time, hasPrevious: ?bool = null };

/// A card, list, or board in the archive.
pub const Archived = struct {
    type: []const u8,
    id: Id,
    code: ?[]const u8,
    name: []const u8,
    boardId: Id,
    boardName: []const u8,
    listName: ?[]const u8,
    /// Cards in an archived list that come back with it, or lists in an archived board.
    count: i64,
    /// For lists, how many more cards it has that were archived before it.
    earlier: i64,
    earlierNames: ?Raw,
    archivedAt: Time,
};
pub const FullChecklist = struct { checklist: Checklist, items: []const Item };
pub const Attachment = struct { id: Id, cardId: Id, name: []const u8, size: i64, type: []const u8, hasPreview: bool, createdAt: Time };

/// The Go server's description in internal/access/model.go says what each is.
pub const Agent = struct { id: Id, name: []const u8, color: []const u8, icon: ?[]const u8, kind: []const u8, keyEnding: ?[]const u8, createdAt: Time, lastActiveAt: ?Time = null, readOnly: bool, paused: bool };

pub const BoardView = struct { seq: i64, board: Board, role: Role, people: []const Member, lists: []const List, cards: []const Card, older: ?[]const Older = null, descriptions: ?[]const Description = null, comments: ?[]const Comment = null };

/// The cards that a list leaves out, because it shows only its last ones, and where they start.
pub const Older = struct { listId: Id, count: i64, from: []const u8 };
pub const LatestCards = struct { seq: i64, cards: []const Card, older: ?Older };

pub const CardView = struct {
    seq: i64,
    card: Card,
    listName: []const u8,
    description: []const u8,
    checklists: []const Checklist,
    items: []const Item,
    links: []const Link,
    comments: []const Comment,
    history: []const HistoryEntry,
    attachments: []const Attachment,
};

pub const FoundCard = struct {
    id: Id,
    code: []const u8,
    boardId: Id,
    listId: Id,
    title: []const u8,
    position: []const u8,
    hasDescription: bool,
    itemsDone: i64,
    itemsTotal: i64,
    comments: i64,
    attachments: i64,
    assignee: ?ActorRef,
    createdAt: Time,
    inListSince: Time,
    assignedAt: ?Time,
    archivedAt: ?Time,
    due: ?[]const u8,
    labels: ?Raw,
    listName: []const u8,
    boardName: []const u8,
    listColor: []const u8,
    /// Left out when the title has all the words.
    found: ?FoundText,
};

/// A card that somebody has, with where it is.
pub const AssignedCard = struct {
    id: Id,
    code: []const u8,
    boardId: Id,
    listId: Id,
    title: []const u8,
    position: []const u8,
    hasDescription: bool,
    itemsDone: i64,
    itemsTotal: i64,
    comments: i64,
    attachments: i64,
    assignee: ?ActorRef,
    createdAt: Time,
    inListSince: Time,
    assignedAt: ?Time,
    archivedAt: ?Time,
    due: ?[]const u8,
    labels: ?Raw,
    listName: []const u8,
    listColor: []const u8,
    boardName: []const u8,
    /// Only the start of the text, and not when whoever has the card wrote it.
    lastComment: ?Comment = null,
};

/// How many cards somebody has in a list for cards that are done.
pub const DoneCards = struct { boardId: Id, boardName: []const u8, listId: Id, listName: []const u8, listColor: []const u8, count: i64 };
/// more is true or left out.
pub const Assigned = struct { seq: i64, cards: []const AssignedCard, done: []const DoneCards, more: ?bool = null };

/// The part of a text on a card that somebody was looking for. Only a comment has an author.
pub const FoundText = struct { in: enum { description, item, comment }, text: []const u8, author: ?ActorRef };
/// archived is how many there are in the archive, and left out when there are none.
/// counts and assignees are only there when they were asked for.
pub const Found = struct { cards: []const FoundCard, more: bool, archived: ?i64 = null, counts: ?[]const AlikeCards = null, assignees: ?[]const ActorRef = null, labels: ?[]const LabelColors = null };
/// How many cards of a board are the same to a filter.
pub const AlikeCards = struct { boardId: Id, labels: ?Raw, assignee: ?Id, due: ?Due, cards: i64 };
/// The IDs of cards with some words.
pub const Having = struct { cards: []const Id };
pub const Activity = struct { seq: i64, events: []const Raw };
pub const ChangedCard = struct { card: Card, listName: []const u8, comments: ?[]const Comment };

// Events

pub const ListRef = struct { id: Id, name: []const u8 };
pub const Seen = struct { after: i64, through: i64 };
pub const Change = struct {
    kind: []const u8,
    id: Id,
    value: ?Raw,

    /// Whether it is the end of something that earlier events can have texts of.
    pub fn gone(x: Change) bool {
        return x.value == null and among(x.kind, &.{ "card", "checklist", "item", "link", "comment", "attachment" });
    }

    /// Whether it has texts that go when the thing is deleted.
    pub fn holds(x: Change) bool {
        return x.value != null and among(x.kind, &.{ "card", "description", "checklist", "item", "link", "comment", "attachment" });
    }
};

fn among(s: []const u8, all: []const []const u8) bool {
    for (all) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

pub const Event = struct {
    seq: i64,
    type: []const u8,
    at: Time,
    actor: ActorRef,
    boardId: ?Id,
    cardId: ?Id,
    title: ?[]const u8,
    code: ?[]const u8,
    listId: ?Id,
    from: ?ListRef,
    did: ?[]const []const u8,
    /// Who a card was given to.
    assignee: ?ActorRef,
    commentId: ?Id,
    excerpt: ?[]const u8,
    client: ?[]const u8,
    seen: ?Seen,
    /// Who gets to see it, when that isn't everyone on its board, or everyone. It is only kept, and
    /// never sent.
    to: ?[]const Id = null,
    changes: []const Change,
};

/// Writes an event in the order it was made in. PostgreSQL keeps JSON in an order of its own.
pub fn eventInOrder(a: std.mem.Allocator, payload: []const u8) ![]const u8 {
    return written(a, try std.json.parseFromSliceLeaky(std.json.Value, a, payload, .{}));
}

/// An event as it is sent, without who it is for.
pub fn eventToSend(a: std.mem.Allocator, payload: []const u8) ![]const u8 {
    var v = try std.json.parseFromSliceLeaky(std.json.Value, a, payload, .{});
    _ = v.object.orderedRemove("to");
    return written(a, v);
}

/// An event as it is once some things are deleted: without their values and texts. Null when it had none.
pub fn eventWithout(a: std.mem.Allocator, payload: []const u8, ids: []const Id) !?[]const u8 {
    var v = try std.json.parseFromSliceLeaky(std.json.Value, a, payload, .{});
    const e = &v.object;
    const text = struct {
        fn f(o: *const std.json.ObjectMap, name: []const u8) []const u8 {
            return if (o.get(name)) |x| if (x == .string) x.string else "" else "";
        }
    }.f;
    const card = among(text(e, "cardId"), ids);
    var changed = false;
    if (e.getPtr("changes")) |all| if (all.* == .array) {
        var kept: std.json.Array = .init(a);
        for (all.array.items) |x| {
            const kind = text(&x.object, "kind");
            const has_value = if (x.object.get("value")) |y| y != .null else false;
            if (has_value and (among(text(&x.object, "id"), ids) or (card and !among(kind, &.{ "board", "list", "card", "member" })))) {
                changed = true;
            } else try kept.append(x);
        }
        all.* = .{ .array = kept };
    };
    if (card or among(text(e, "commentId"), ids)) changed = e.orderedRemove("excerpt") or changed;
    return if (changed) try written(a, v) else null;
}

/// An end of some lines of the history, and what comes in its place. head is how those lines start.
pub const Line = struct { head: []const u8, tail: []const u8, now: []const u8 };

/// An event with another name for a person, and without their picture. Null when they aren't in it.
pub fn eventRenamed(a: std.mem.Allocator, payload: []const u8, person: Id, name: []const u8, lines: []const Line) !?[]const u8 {
    var v = try std.json.parseFromSliceLeaky(std.json.Value, a, payload, .{});
    var r: Renaming = .{ .a = a, .person = person, .name = name, .lines = lines };
    if (v.object.getPtr("did")) |did| if (did.* == .array) for (did.array.items) |*x| try r.line(x);
    try r.walk(&v);
    return if (r.changed) try written(a, v) else null;
}

const Renaming = struct {
    a: std.mem.Allocator,
    person: Id,
    name: []const u8,
    lines: []const Line,
    changed: bool = false,

    /// Finds people as an actor, with a personId, and as somebody on a board or a team.
    fn walk(r: *Renaming, v: *std.json.Value) !void {
        switch (v.*) {
            .array => |*l| for (l.items) |*x| try r.walk(x),
            .object => |*o| {
                const automated = if (o.get("automated")) |x| x == .bool and x.bool else false;
                if (r.is(o.get("personId")) and automated) {
                    try o.put(r.a, "for", .{ .string = r.name });
                    r.changed = true;
                } else if (o.contains("name") and (r.is(o.get("personId")) or r.is(o.get("id")))) {
                    try o.put(r.a, "name", .{ .string = r.name });
                    _ = o.orderedRemove("picture");
                    r.changed = true;
                }
                // A line of the history. Comments have a text too, which is theirs.
                if (o.contains("actor")) if (o.getPtr("text")) |x| try r.line(x);
                for (o.values()) |*x| try r.walk(x);
            },
            else => {},
        }
    }

    fn is(r: *const Renaming, v: ?std.json.Value) bool {
        const x = v orelse return false;
        return x == .string and std.mem.eql(u8, x.string, r.person);
    }

    fn line(r: *Renaming, v: *std.json.Value) !void {
        if (v.* != .string) return;
        for (r.lines) |l| if (std.mem.startsWith(u8, v.string, l.head) and std.mem.endsWith(u8, v.string, l.tail)) {
            v.* = .{ .string = try std.mem.concat(r.a, u8, &.{ v.string[0 .. v.string.len - l.tail.len], l.now }) };
            r.changed = true;
            return;
        };
    }
};

test eventRenamed {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const said =
        \\{"seq":4,"type":"card.assigned","actor":{"name":"Codex","automated":true,"personId":"l","for":"Linda"},"did":["assigned this card to Linda"],"changes":[{"kind":"history","id":"h","value":{"id":"h","cardId":"a","actor":{"name":"Linda","automated":false,"personId":"l","picture":"p"},"text":"assigned this card to Linda"}},{"kind":"comment","id":"c","value":{"id":"c","cardId":"a","text":"assigned this card to Linda"}}]}
    ;
    const lines = [_]Line{.{ .head = "assigned this card to Linda", .tail = "assigned this card to Linda", .now = "assigned this card to Nobody" }};
    try std.testing.expectEqual(null, try eventRenamed(a, said, "x", "Nobody", &.{}));
    try std.testing.expectEqualStrings(
        \\{"seq":4,"type":"card.assigned","actor":{"name":"Codex","automated":true,"personId":"l","for":"Nobody"},"did":["assigned this card to Nobody"],"changes":[{"kind":"history","id":"h","value":{"id":"h","cardId":"a","actor":{"name":"Nobody","automated":false,"personId":"l"},"text":"assigned this card to Nobody"}},{"kind":"comment","id":"c","value":{"id":"c","cardId":"a","text":"assigned this card to Linda"}}]}
    , (try eventRenamed(a, said, "l", "Nobody", &lines)).?);
}

fn written(a: std.mem.Allocator, v: std.json.Value) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try ordered(Event, &out.writer, v);
    return out.written();
}

fn ordered(comptime T: type, w: *std.Io.Writer, v: std.json.Value) !void {
    if (T != Raw and T != Time) switch (@typeInfo(T)) {
        .optional => |o| return ordered(o.child, w, v),
        .@"struct" => |info| if (v == .object) {
            var before: u8 = '{';
            inline for (info.field_names, info.field_types) |name, F| if (v.object.get(name)) |x| {
                try w.print("{c}\"" ++ name ++ "\":", .{before});
                if (T == Change and F == ?Raw) try orderedValue(w, v.object.get("kind").?.string, x) else try ordered(F, w, x);
                before = ',';
            };
            return w.writeAll(if (before == '{') "{}" else "}");
        },
        .pointer => |p| if (p.child != u8 and v == .array) {
            try w.writeByte('[');
            for (v.array.items, 0..) |x, i| {
                if (i > 0) try w.writeByte(',');
                try ordered(p.child, w, x);
            }
            return w.writeByte(']');
        },
        else => {},
    };
    try std.json.Stringify.value(v, .{}, w);
}

/// What a change is about, by its kind.
const Kinds = struct { board: Board, list: List, card: Card, description: Description, checklist: Checklist, item: Item, link: Link, comment: Comment, attachment: Attachment, history: HistoryEntry, agent: Agent, person: PersonRef, member: Member, label: Relabel };

fn orderedValue(w: *std.Io.Writer, kind: []const u8, v: std.json.Value) !void {
    inline for (@typeInfo(Kinds).@"struct".field_names, @typeInfo(Kinds).@"struct".field_types) |name, T| {
        if (std.mem.eql(u8, name, kind)) return ordered(T, w, v);
    }
    return std.json.Stringify.value(v, .{}, w);
}

test eventWithout {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const said =
        \\{"seq":4,"type":"comment.added","cardId":"a","commentId":"c","excerpt":"Hi","changes":[{"kind":"comment","id":"c","value":{"id":"c","cardId":"a","text":"Hi"}},{"kind":"card","id":"a","value":{"id":"a","title":"One"}},{"kind":"item","id":"i","value":null}]}
    ;
    // Nothing of it, its comment, and its card.
    try std.testing.expectEqual(null, try eventWithout(a, said, &.{ "x", "i" }));
    try std.testing.expectEqualStrings(
        \\{"seq":4,"type":"comment.added","cardId":"a","commentId":"c","changes":[{"kind":"card","id":"a","value":{"id":"a","title":"One"}},{"kind":"item","id":"i","value":null}]}
    , (try eventWithout(a, said, &.{"c"})).?);
    try std.testing.expectEqualStrings(
        \\{"seq":4,"type":"comment.added","cardId":"a","commentId":"c","changes":[{"kind":"item","id":"i","value":null}]}
    , (try eventWithout(a, said, &.{"a"})).?);
}

test eventInOrder {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const given = "{\"at\": \"2026-01-01T00:00:00Z\", \"seq\": 3, \"did\": [\"a \\\" b\"], \"type\": \"x\", \"actor\": {\"name\": \"é\", \"automated\": true}, \"changes\": [{\"id\": \"1\", \"kind\": \"card\", \"value\": {\"title\": \"t\", \"id\": \"1\"}}, {\"id\": \"2\", \"kind\": \"y\"}]}";
    const want = "{\"seq\":3,\"type\":\"x\",\"at\":\"2026-01-01T00:00:00Z\",\"actor\":{\"name\":\"é\",\"automated\":true},\"did\":[\"a \\\" b\"],\"changes\":[{\"kind\":\"card\",\"id\":\"1\",\"value\":{\"id\":\"1\",\"title\":\"t\"}},{\"kind\":\"y\",\"id\":\"2\"}]}";
    try std.testing.expectEqualStrings(want, try eventInOrder(arena.allocator(), given));
}

// What requests bring

pub const Placement = struct { after: ?Id = null, first: bool = false };
pub const BoardColor = enum { blue, plum, forest, coral, yellow, teal, lime, rose };
pub const ListColor = enum { none, sky, lime, amber, rose, lilac };
pub const NewBoard = struct { id: ?Id = null, name: []const u8, code: []const u8 = "", color: ?BoardColor = null, lists: ?[]const []const u8 = null, listIds: []const Id = &.{} };
pub const BoardPatch = struct { name: ?[]const u8 = null, code: ?[]const u8 = null, color: ?BoardColor = null, cardFront: ?[]const u8 = null, dueSoon: ?i64 = null, labelPlace: ?LabelPlace = null };
pub const LabelPlace = enum { under, above, hidden };
pub const LabelColor = enum { red, orange, yellow, green, teal, blue, violet, pink, gray };
pub const NewView = struct { id: ?Id = null, name: []const u8, labels: []const []const u8 = &.{}, allLabels: bool = false, people: []const []const u8 = &.{}, due: []const Due = &.{}, text: []const u8 = "" };
/// after is another view, and what isn't there stays as it is.
pub const ViewPatch = struct { name: ?[]const u8 = null, labels: ?[]const []const u8 = null, allLabels: ?bool = null, people: ?[]const []const u8 = null, due: ?[]const Due = null, text: ?[]const u8 = null, after: ?[]const u8 = null, first: bool = false };
pub const LabelPatch = struct { name: []const u8, color: ?LabelColor = null, newName: ?[]const u8 = null, value: ?[]const u8 = null, newValue: ?[]const u8 = null };
pub const NewList = struct { id: ?Id = null, after: ?Id = null, first: bool = false, name: []const u8, color: ListColor = .none, cardLimit: i64 = 0, showLast: i64 = 0, showDays: bool = false, done: bool = false };
pub const ListPatch = struct { name: ?[]const u8 = null, color: ?ListColor = null, cardLimit: ?i64 = null, showLast: ?i64 = null, showDays: ?bool = null, done: ?bool = null, collapsed: ?bool = null };
pub const NewCard = struct { id: ?Id = null, after: ?Id = null, first: bool = false, title: []const u8, description: []const u8 = "", assignee: []const u8 = "", due: []const u8 = "", labels: []const []const u8 = &.{} };
pub const Replacement = struct { old: []const u8, new: []const u8 };
pub const CardPatch = struct { title: ?[]const u8 = null, description: ?[]const u8 = null, replace: []const Replacement = &.{}, assignee: ?[]const u8 = null, due: ?[]const u8 = null, addLabels: []const []const u8 = &.{}, removeLabels: []const []const u8 = &.{} };
pub const MoveCard = struct { after: ?Id = null, first: bool = false, boardId: []const u8 = "", listId: Id };
pub const CardChange = struct {
    after: ?Id = null,
    first: bool = false,
    cardId: Id,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    replace: []const Replacement = &.{},
    /// Only to go to another one.
    boardId: []const u8 = "",
    listId: Id = "",
    /// Empty is nobody.
    assignee: ?[]const u8 = null,
    /// A day, and empty is none.
    due: ?[]const u8 = null,
    addLabels: []const []const u8 = &.{},
    removeLabels: []const []const u8 = &.{},
    comment: ?[]const u8 = null,
};
pub const CardChanges = struct { cards: []const CardChange };
pub const NewChecklist = struct { id: ?Id = null, name: []const u8 };
pub const Name = struct { name: []const u8 };
pub const NewText = struct { id: ?Id = null, text: []const u8 };
pub const Text = struct { text: []const u8 };
pub const NewLink = struct { id: ?Id = null, url: []const u8, name: []const u8 = "" };
pub const Address = struct { url: []const u8 };
pub const ItemPatch = struct { text: ?[]const u8 = null, done: ?bool = null };

test "times" {
    const t = std.testing;
    var b: [27]u8 = undefined;
    for ([_][2][]const u8{
        .{ "1970-01-01T00:00:00Z", "1970-01-01T00:00:00Z" },
        .{ "2024-02-29T23:59:59.5+01:00", "2024-02-29T22:59:59.5Z" },
        .{ "2026-12-31T23:30:00.1234567-01:00", "2027-01-01T00:30:00.123456Z" },
        .{ "2000-03-01T00:00:00Z", "2000-03-01T00:00:00Z" },
    }) |x| try t.expectEqualStrings(x[1], Time.parse(x[0]).?.text(&b));
    for ([_][]const u8{ "", "2023-02-29T00:00:00Z", "2026-13-01T00:00:00Z", "2026-01-01", "2026-01-01T00:00:00", "2026-01-01T00:00:00.Z" }) |x| try t.expectEqual(null, Time.parse(x));
}
