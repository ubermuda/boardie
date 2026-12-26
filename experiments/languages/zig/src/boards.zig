//! What can be done to boards, and what follows from it. Every change, its history and its event
//! are saved together.
const std = @import("std");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const live = @import("live.zig");
const R = *rules.Request;
const C = *store.Connection;
const E = rules.Request.Error;
const Id = m.Id;
const eql = std.mem.eql;

pub const Actor = struct {
    owner: Id,
    agent: ?Id = null,
    name: []const u8 = "Owner",
    color: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    read_only: bool = false,

    /// Refuses agents that can only read.
    pub fn mayChange(a: Actor, r: R) E!void {
        if (a.read_only) return r.fail(403, "You have read-only access, so you can’t change anything. The owner can change that in Settings, under “Agents and scripts”.", .{});
    }

    pub fn automated(a: Actor) bool {
        return a.agent != null;
    }
    fn ref(a: Actor) m.ActorRef {
        return .{ .name = a.name, .automated = a.automated(), .agentId = a.agent, .color = a.color, .icon = a.icon };
    }
};

const archive_first = "Only archived items can be deleted. Archive it first.";

fn same(a: anytype, b: @TypeOf(a)) bool {
    inline for (@typeInfo(@TypeOf(a)).@"struct".field_names) |f| {
        const x, const y = .{ @field(a, f), @field(b, f) };
        if (!(if (@TypeOf(x) == []const u8) eql(u8, x, y) else std.meta.eql(x, y))) return false;
    }
    return true;
}

// Finding things

pub fn boardId(c: C, r: R, owner: Id, name: []const u8) E!Id {
    if (try rules.parseId(r.a, name)) |id| return id;
    const code = try rules.upper(r.a, name);
    if (!rules.isBoardCode(code)) return r.fail(422, "\"{s}\" is not a valid ID or code.", .{name});
    return store.boardByCode(c, r, owner, code);
}

fn findBoard(c: C, r: R, owner: Id, name: []const u8) E!m.Board {
    return store.board(c, r, owner, try boardId(c, r, owner, name));
}

fn cardId(c: C, r: R, owner: Id, name: []const u8) E!Id {
    if (try rules.parseId(r.a, name)) |id| return id;
    const code, const number = rules.cardCode(try rules.upper(r.a, name)) orelse return r.fail(422, "\"{s}\" is not a valid ID or code.", .{name});
    return store.cardByCode(c, r, owner, code, number);
}

fn findCard(c: C, r: R, owner: Id, name: []const u8) E!m.Card {
    return store.card(c, r, owner, try cardId(c, r, owner, name));
}

fn withId(all: []const m.List, id: Id) ?usize {
    return for (all, 0..) |l, i| {
        if (eql(u8, l.id, id)) break i;
    } else null;
}

/// Finds a list of a board by its ID or name, and never guesses.
fn pickList(r: R, all: []const m.List, given: []const u8) E!m.List {
    if (try rules.parseId(r.a, given)) |id| return all[withId(all, id) orelse return r.fail(404, "That list isn’t on this board.", .{})];
    const name = try rules.joined(r.a, given);
    const small = try rules.lower(r.a, name);
    var names: std.ArrayList(u8) = .empty;
    var ids: std.ArrayList(u8) = .empty;
    var found: ?m.List = null;
    var n: usize = 0;
    for (all, 0..) |l, i| {
        try names.print(r.a, "{s}“{s}”", .{ if (i > 0) ", " else "", try rules.short(r.a, l.name) });
        if (!eql(u8, small, try rules.lower(r.a, l.name))) continue;
        try ids.print(r.a, "{s}{s}", .{ if (n > 0) ", " else "", l.id });
        found = l;
        n += 1;
    }
    if (n == 1) return found.?;
    const s = try rules.short(r.a, name);
    if (n == 0) return r.fail(404, "There is no list called “{s}” on this board. It has: {s}.", .{ s, names.items });
    return r.fail(409, "More than one list is called “{s}”. Use the ID of the one you mean: {s}.", .{ s, ids.items });
}

fn between(r: R, a: []const u8, b: []const u8) E![]const u8 {
    return rules.between(r.a, a, b) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.BadPlace => r.internal("no place between {s} and {s}", .{ a, b }),
    };
}

fn checkPlace(r: R, p: m.Placement) E!void {
    if (p.after != null and p.first) return r.fail(422, "Say after or first, not both.", .{});
}

/// The position for a list placed among its siblings, which don't include it.
fn place(r: R, siblings: []const m.List, p: m.Placement) E![]const u8 {
    try checkPlace(r, p);
    const i = if (p.after) |after|
        1 + (withId(siblings, try rules.clean(r.a, after)) orelse return r.fail(422, "The list to place it after isn’t on this board.", .{}))
    else if (p.first) 0 else siblings.len;
    return between(r, if (i > 0) siblings[i - 1].position else "", if (i < siblings.len) siblings[i].position else "");
}

/// One change being made: what it is about, and what it does.
pub const Write = struct {
    t: *Tx,
    type: []const u8,
    board: Id = "",
    card: ?m.Card = null,
    list: Id = "",
    from: ?m.ListRef = null,
    comment: Id = "",
    excerpt: []const u8 = "",
    did: std.ArrayList([]const u8) = .empty,
    changes: std.ArrayList(m.Change) = .empty,
    seen: ?m.Seen = null,

    fn tell(w: *Write, comptime format: []const u8, args: anytype) E!void {
        try w.did.append(w.t.r.a, try w.t.r.print(format, args));
    }
    pub fn set(w: *Write, kind: []const u8, id: Id, v: anytype) E!void {
        try w.changes.append(w.t.r.a, .{ .kind = kind, .id = id, .value = .{ .text = try rules.json(w.t.r.a, v) } });
    }
    pub fn gone(w: *Write, kind: []const u8, id: Id) E!void {
        try w.changes.append(w.t.r.a, .{ .kind = kind, .id = id, .value = null });
    }
    fn setList(w: *Write, l: m.List) E!void {
        w.list = l.id;
        try w.set("list", l.id, l);
    }
    fn about(w: *Write, x: m.Card) void {
        w.card = x;
        w.list = x.listId;
    }
    fn setCard(w: *Write, x: m.Card) E!void {
        w.about(x);
        try w.set("card", x.id, x);
    }

    fn history(w: *Write, card: Id, previous: ?[]const u8, comptime format: []const u8, args: anytype) E!void {
        const r = w.t.r;
        const h: m.HistoryEntry = .{
            .id = try r.newId(),
            .cardId = card,
            .actor = w.t.actor.ref(),
            .text = try r.print(format, args),
            .at = r.now(),
            .hasPrevious = if (previous != null) true else null,
        };
        try store.insertHistory(w.t.c, r, h, previous);
        try w.set("history", h.id, h);
        try w.did.append(r.a, h.text);
    }

    /// Saves the event, and what to publish. One that changes nothing publishes nothing.
    pub fn save(w: *Write) E!void {
        if (w.changes.items.len == 0 and w.seen == null) return;
        const t = w.t;
        const seq = try store.nextSeq(t.c, t.r, t.actor.owner);
        const at = t.r.now();
        const e: m.Event = .{
            .seq = seq,
            .type = w.type,
            .at = at,
            .actor = t.actor.ref(),
            .boardId = some(w.board),
            // A list has cards too, but its event isn't about one.
            .cardId = if (w.card) |x| x.id else null,
            .title = if (w.card) |x| some(x.title) else null,
            .code = if (w.card) |x| some(x.code) else null,
            .listId = some(w.list),
            .from = w.from,
            .did = if (w.did.items.len > 0) w.did.items else null,
            .commentId = some(w.comment),
            .excerpt = some(w.excerpt),
            .client = some(t.client),
            .seen = w.seen,
            .changes = w.changes.items,
        };
        const payload = try rules.json(t.r.a, e);
        const unseen = t.actor.automated() and w.board.len > 0 and w.did.items.len > 0;
        try store.insertEvent(t.c, t.r, t.actor.owner, seq, payload, at, !unseen);
        try t.said.append(t.r.a, .{ .seq = seq, .board = w.board, .hidden = w.seen != null or std.mem.startsWith(u8, w.type, "agent."), .payload = payload });
    }

    // What a change is about, which can't be archived.

    fn activeBoard(w: *Write, name: []const u8) E!m.Board {
        const b = try findBoard(w.t.c, w.t.r, w.t.actor.owner, name);
        w.board = b.id;
        if (b.archivedAt != null) return w.t.r.fail(409, "This board is archived. Restore it first.", .{});
        return b;
    }

    fn homeBoard(w: *Write, id: Id) E!void {
        const b = try findBoard(w.t.c, w.t.r, w.t.actor.owner, id);
        w.board = b.id;
        if (b.archivedAt != null) return w.t.r.fail(409, "Restore its board first.", .{});
    }

    fn activeList(w: *Write, id: Id) E!m.List {
        const l = try store.list(w.t.c, w.t.r, w.t.actor.owner, id);
        if (l.archivedAt != null) return w.t.r.fail(409, "This list is archived. Restore it first.", .{});
        _ = try w.activeBoard(l.boardId);
        return l;
    }

    fn activeCard(w: *Write, name: []const u8) E!m.Card {
        const x = try findCard(w.t.c, w.t.r, w.t.actor.owner, name);
        w.about(x);
        if (x.archivedAt != null) return w.t.r.fail(409, "This card is archived. Restore it first.", .{});
        _ = try w.activeList(x.listId);
        return x;
    }

    /// Updates the checklist numbers on the front of a card.
    fn recount(w: *Write, card: m.Card) E!void {
        var x = card;
        const all = try store.items(w.t.c, w.t.r, x.id);
        x.itemsDone = 0;
        for (all) |i| x.itemsDone += @intFromBool(i.done);
        x.itemsTotal = @intCast(all.len);
        if (x.itemsDone == card.itemsDone and x.itemsTotal == card.itemsTotal) return;
        try w.setCard(x);
        try store.updateCard(w.t.c, w.t.r, x);
    }
};

fn some(s: []const u8) ?[]const u8 {
    return if (s.len > 0) s else null;
}

const Told = struct { seq: i64, board: Id, hidden: bool, payload: []const u8 };

/// A transaction that changes things, for one actor.
pub const Tx = struct {
    c: C,
    r: R,
    actor: Actor,
    client: []const u8,
    said: std.ArrayList(Told) = .empty,
    /// Whether somebody may have lost access.
    recheck: bool = false,

    pub fn begin(t: *Tx, event: []const u8) Write {
        return .{ .t = t, .type = event };
    }

    /// The position for a card placed in a list. The card itself is ignored when it is there.
    fn cardPosition(t: *Tx, list: Id, card: Id, p: m.Placement) E![]const u8 {
        const c, const r = .{ t.c, t.r };
        try checkPlace(r, p);
        if (p.after) |after| {
            const wrong = "The card to place it after isn’t in that list.";
            const prev = findCard(c, r, t.actor.owner, after) catch |e| {
                return if (e == error.Known and r.status == 404) r.fail(422, wrong, .{}) else e;
            };
            if (!eql(u8, prev.listId, list) or prev.archivedAt != null or eql(u8, prev.id, card)) return r.fail(422, wrong, .{});
            return between(r, prev.position, try store.positionAfter(c, r, list, prev.position, card));
        }
        if (p.first) return between(r, "", try store.positionAfter(c, r, list, "", card));
        return between(r, try store.lastPosition(c, r, list, card), "");
    }

    // Boards

    pub fn createBoard(t: *Tx, n: m.NewBoard) E!m.Board {
        const c, const r, const owner = .{ t.c, t.r, t.actor.owner };
        const lists = n.lists orelse &[_][]const u8{ "To do", "Doing", "Done" };
        if (n.listIds.len > 0 and n.listIds.len != lists.len) return r.fail(422, "Give one ID for each list.", .{});
        const name = try r.line("The board name", n.name, rules.max_name);
        const colors = std.enums.values(m.BoardColor);
        const color = n.color orelse colors[(try store.boards(c, r, owner)).len % colors.len];
        const code = if (n.code.len > 0) try rules.upper(r.a, rules.trim(n.code)) else try rules.freeCode(r.a, name, try store.codes(c, r, owner));
        if (!rules.isBoardCode(code)) return r.fail(422, "The code needs 2 to 10 letters and digits, and starts with a letter.", .{});
        const b: m.Board = .{ .id = try r.orNew(n.id), .code = code, .name = name, .color = @tagName(color), .createdAt = r.now() };
        var w = t.begin("board.created");
        w.board = b.id;
        try store.insertBoard(c, r, owner, b);
        try t.claim(b.id, b.code);
        try w.set("board", b.id, b);
        var position: []const u8 = "";
        for (lists, 0..) |list, i| {
            position = try between(r, position, "");
            const l: m.List = .{
                .id = try r.orNew(if (n.listIds.len > 0) n.listIds[i] else null),
                .boardId = b.id,
                .name = try r.line("The list name", list, rules.max_name),
                .color = "none",
                .cardLimit = 0,
                .collapsed = false,
                .position = position,
            };
            try store.insertList(c, r, l);
            try w.set("list", l.id, l);
        }
        try w.save();
        return b;
    }

    pub fn archiveBoard(t: *Tx, id: []const u8) E!void {
        var w = t.begin("board.archived");
        var b = try w.activeBoard(id);
        b.archivedAt = t.r.now();
        try w.tell("archived this board", .{});
        try w.set("board", b.id, b);
        try store.updateBoard(t.c, t.r, b);
        try w.save();
    }

    pub fn restoreBoard(t: *Tx, id: []const u8) E!void {
        var w = t.begin("board.restored");
        var b = try findBoard(t.c, t.r, t.actor.owner, id);
        if (b.archivedAt == null) return;
        w.board = b.id;
        b.archivedAt = null;
        try w.tell("restored this board", .{});
        try w.set("board", b.id, b);
        try store.updateBoard(t.c, t.r, b);
        try w.save();
    }

    pub fn deleteBoard(t: *Tx, id: []const u8) E!void {
        var w = t.begin("board.deleted");
        const b = try findBoard(t.c, t.r, t.actor.owner, id);
        if (b.archivedAt == null) return t.r.fail(409, archive_first, .{});
        w.board = b.id;
        try w.gone("board", b.id);
        try store.deleteBoard(t.c, t.r, b.id);
        try w.save();
    }

    pub fn updateBoard(t: *Tx, id: []const u8, p: m.BoardPatch) E!m.Board {
        const r = t.r;
        var w = t.begin("board.updated");
        var b = try w.activeBoard(id);
        const was = b;
        if (p.name) |name| b.name = try r.line("The board name", name, rules.max_name);
        if (p.code) |code| {
            b.code = try rules.upper(r.a, rules.trim(code));
            if (!rules.isBoardCode(b.code)) return r.fail(422, "The code needs 2 to 10 letters and digits, and starts with a letter.", .{});
            try t.claim(b.id, b.code);
        }
        if (p.color) |color| b.color = @tagName(color);
        if (same(b, was)) return b;
        if (!eql(u8, b.name, was.name)) try w.tell("renamed this board from “{s}”", .{try rules.short(r.a, was.name)});
        if (!eql(u8, b.code, was.code)) try w.tell("changed the code of this board from {s} to {s}", .{ was.code, b.code });
        if (!eql(u8, b.color, was.color)) try w.tell("changed the color of this board", .{});
        try w.set("board", b.id, b);
        try store.updateBoard(t.c, r, b);
        try w.save();
        return b;
    }

    /// Gives a board a code. One it had before is still its own.
    fn claim(t: *Tx, id: Id, code: []const u8) E!void {
        const has = try store.claimCode(t.c, t.r, t.actor.owner, id, code);
        if (eql(u8, has, id)) return;
        const b = try store.board(t.c, t.r, t.actor.owner, has);
        const name = try rules.short(t.r.a, b.name);
        if (eql(u8, b.code, code)) return t.r.fail(409, "The board “{s}” has the code {s}. Choose another one.", .{ name, code });
        return t.r.fail(409, "{s} was the code of the board “{s}”, and still leads there. Choose another one.", .{ code, name });
    }

    pub fn see(t: *Tx, id: []const u8, seen: m.Seen) E!void {
        var w = t.begin("activity.seen");
        const b = try findBoard(t.c, t.r, t.actor.owner, id);
        if (try store.seeEvents(t.c, t.r, t.actor.owner, b.id, seen) == 0) return;
        w.board = b.id;
        w.seen = seen;
        try w.save();
    }

    // Lists

    fn apply(t: *Tx, l: *m.List, p: m.ListPatch) E!void {
        if (p.name) |name| l.name = try t.r.line("The list name", name, rules.max_name);
        if (p.color) |color| l.color = @tagName(color);
        if (p.cardLimit) |limit| {
            if (limit < 0 or limit > rules.max_card_limit) return t.r.fail(422, "The card limit must be between 0 and {d}. 0 means no limit.", .{rules.max_card_limit});
            l.cardLimit = limit;
        }
        if (p.collapsed) |collapsed| l.collapsed = collapsed;
    }

    pub fn createList(t: *Tx, board: []const u8, n: m.NewList) E!m.List {
        const r = t.r;
        const id = try r.orNew(n.id);
        var w = t.begin("list.created");
        const b = try w.activeBoard(board);
        var l: m.List = .{ .id = id, .boardId = b.id, .name = "", .color = "", .cardLimit = 0, .collapsed = false, .position = "" };
        try t.apply(&l, .{ .name = n.name, .color = n.color, .cardLimit = n.cardLimit });
        l.position = try place(r, try store.lists(t.c, r, b.id), .{ .after = n.after, .first = n.first });
        try w.setList(l);
        try w.tell("added the list {s}", .{try rules.short(r.a, l.name)});
        try store.insertList(t.c, r, l);
        try w.save();
        return l;
    }

    pub fn updateList(t: *Tx, id: Id, p: m.ListPatch) E!m.List {
        const r = t.r;
        var w = t.begin("list.updated");
        var l = try w.activeList(id);
        const was = l;
        try t.apply(&l, p);
        if (same(l, was)) return l;
        const name = try rules.short(r.a, l.name);
        if (!eql(u8, l.name, was.name)) try w.tell("renamed the list {s} to {s}", .{ try rules.short(r.a, was.name), name });
        if (!eql(u8, l.color, was.color)) try w.tell("changed the color of the list {s}", .{name});
        if (l.cardLimit != was.cardLimit) try w.tell("changed the card limit of the list {s}", .{name});
        try w.setList(l);
        try store.updateList(t.c, r, l);
        try w.save();
        return l;
    }

    pub fn moveList(t: *Tx, id: Id, to: m.Placement) E!m.List {
        const r = t.r;
        var w = t.begin("list.moved");
        var l = try w.activeList(id);
        if (to.after) |after| if (eql(u8, try rules.clean(r.a, after), l.id)) return l;
        var siblings: std.ArrayList(m.List) = .fromOwnedSlice(try store.lists(t.c, r, l.boardId));
        if (withId(siblings.items, l.id)) |i| _ = siblings.orderedRemove(i);
        l.position = try place(r, siblings.items, to);
        try w.tell("moved the list {s}", .{try rules.short(r.a, l.name)});
        try w.setList(l);
        try store.updateList(t.c, r, l);
        try w.save();
        return l;
    }

    pub fn archiveList(t: *Tx, id: Id) E!void {
        var w = t.begin("list.archived");
        var l = try w.activeList(id);
        l.archivedAt = t.r.now();
        try w.tell("archived the list {s}", .{try rules.short(t.r.a, l.name)});
        try w.setList(l);
        try store.updateList(t.c, t.r, l);
        try w.save();
    }

    pub fn restoreList(t: *Tx, id: Id) E!void {
        const r = t.r;
        var w = t.begin("list.restored");
        var l = try store.list(t.c, r, t.actor.owner, id);
        if (l.archivedAt == null) return;
        try w.homeBoard(l.boardId);
        l.position = try place(r, try store.lists(t.c, r, l.boardId), .{});
        l.archivedAt = null;
        try w.tell("restored the list {s}", .{try rules.short(r.a, l.name)});
        try store.updateList(t.c, r, l);
        try w.setList(l);
        for (try store.cards(t.c, r, l.boardId)) |x| if (eql(u8, x.listId, l.id)) try w.set("card", x.id, x);
        try w.save();
    }

    pub fn deleteList(t: *Tx, id: Id) E!void {
        var w = t.begin("list.deleted");
        const l = try store.list(t.c, t.r, t.actor.owner, id);
        if (l.archivedAt == null) return t.r.fail(409, archive_first, .{});
        w.board = l.boardId;
        w.list = l.id;
        try w.gone("list", l.id);
        try w.tell("deleted the list {s}", .{try rules.short(t.r.a, l.name)});
        try store.deleteList(t.c, t.r, l.id);
        try w.save();
    }

    // Cards

    /// Adds a card to a list that is given by its ID, or by its name when the board is known.
    pub fn addCard(t: *Tx, board: []const u8, list: []const u8, n: m.NewCard) E!m.Card {
        const r = t.r;
        const given = try rules.parseId(r.a, list);
        if (board.len == 0) return t.createCard(given orelse return r.fail(422, "\"{s}\" is not a valid ID. To give a list by its name, also say which board.", .{list}), n);
        var w = t.begin("");
        const b = try w.activeBoard(board);
        const id = given orelse (try pickList(r, try store.lists(t.c, r, b.id), list)).id;
        if (!eql(u8, (try w.activeList(id)).boardId, b.id)) return r.fail(422, "That list isn’t on this board.", .{});
        return t.createCard(id, n);
    }

    pub fn createCard(t: *Tx, list: Id, n: m.NewCard) E!m.Card {
        const r = t.r;
        const id = try r.orNew(n.id);
        const title = try r.line("The title", n.title, rules.max_title);
        try r.length("The description", n.description, rules.max_description);
        var w = t.begin("card.created");
        const l = try w.activeList(list);
        var x: m.Card = .{
            .id = id,
            .code = "",
            .boardId = l.boardId,
            .listId = l.id,
            .title = title,
            .position = try t.cardPosition(l.id, id, .{ .after = n.after, .first = n.first }),
            .hasDescription = n.description.len > 0,
            .createdAt = r.now(),
        };
        x.code = try store.insertCard(t.c, r, x, n.description);
        try w.setCard(x);
        try w.history(x.id, null, "added this card", .{});
        try w.save();
        return x;
    }

    pub fn updateCard(t: *Tx, id: []const u8, p: m.CardPatch) E!m.Card {
        const r = t.r;
        var w = t.begin("card.updated");
        var x = try w.activeCard(id);
        if (p.title) |given| {
            const title = try r.line("The title", given, rules.max_title);
            if (!eql(u8, title, x.title)) {
                const was = x.title;
                x.title = title;
                try store.updateCard(t.c, r, x);
                try w.history(x.id, null, "renamed this card from “{s}”", .{try rules.short(r.a, was)});
            }
        }
        var description = p.description;
        if (p.replace.len > 0) {
            if (description != null) return r.fail(422, "Give a new description or what to replace in it, not both.", .{});
            var text = try store.description(t.c, r, x.id);
            for (p.replace) |change| text = try replaced(r, text, change);
            description = text;
        }
        if (description) |text| try t.describe(&w, &x, text, null);
        if (w.changes.items.len > 0) try w.setCard(x);
        try w.save();
        return x;
    }

    /// Changes a card's description and keeps the earlier one.
    fn describe(t: *Tx, w: *Write, x: *m.Card, text: []const u8, did: ?[]const u8) E!void {
        const r = t.r;
        try r.length("The description", text, rules.max_description);
        const was = try store.description(t.c, r, x.id);
        if (eql(u8, was, text)) return;
        try store.setDescription(t.c, r, x.id, text);
        x.hasDescription = text.len > 0;
        try w.set("description", x.id, m.Description{ .cardId = x.id, .text = text });
        w.excerpt = try rules.changedPart(r.a, was, text);
        if (was.len == 0) return w.history(x.id, null, "{s}", .{did orelse "added a description"});
        try w.history(x.id, was, "{s}", .{did orelse if (text.len == 0) "removed the description" else "changed the description"});
        try store.forgetDescriptions(t.c, r, x.id);
    }

    /// Brings back the description from before a change.
    pub fn restoreDescription(t: *Tx, entry: Id) E!m.Card {
        var w = t.begin("card.updated");
        const d = try store.previousDescription(t.c, t.r, t.actor.owner, entry);
        var x = try w.activeCard(d.cardId);
        try t.describe(&w, &x, d.text, "restored an earlier description");
        if (w.changes.items.len > 0) try w.setCard(x);
        try w.save();
        return x;
    }

    /// Moves a card to another list of the same board, or within its own when none is given.
    pub fn moveCard(t: *Tx, id: []const u8, list: []const u8, place_to: m.Placement) E!m.Card {
        const r = t.r;
        var to = place_to;
        var w = t.begin("card.moved");
        var x = try w.activeCard(id);
        const into = if (list.len == 0) x.listId else try rules.parseId(r.a, list) orelse (try pickList(r, try store.lists(t.c, r, x.boardId), list)).id;
        const l = try w.activeList(into);
        if (!eql(u8, l.boardId, x.boardId)) return r.fail(422, "Cards can only move to a list on the same board.", .{});
        if (to.after) |after| {
            to.after = try cardId(t.c, r, t.actor.owner, after);
            if (eql(u8, to.after.?, x.id)) return x;
        }
        x.position = try t.cardPosition(l.id, x.id, to);
        const moved = !eql(u8, x.listId, l.id);
        if (moved) w.from = .{ .id = x.listId, .name = (try store.list(t.c, r, t.actor.owner, x.listId)).name };
        x.listId = l.id;
        try store.updateCard(t.c, r, x);
        try w.setCard(x);
        if (moved) try w.history(x.id, null, "moved this card to {s}", .{l.name});
        try w.save();
        return x;
    }

    pub fn archiveCard(t: *Tx, id: []const u8) E!void {
        var w = t.begin("card.archived");
        var x = try w.activeCard(id);
        x.archivedAt = t.r.now();
        try w.setCard(x);
        try store.updateCard(t.c, t.r, x);
        try w.history(x.id, null, "archived this card", .{});
        try w.save();
    }

    /// Puts a card back at the end of its list, or of the first one when that is gone.
    pub fn restoreCard(t: *Tx, id: []const u8) E!void {
        const r = t.r;
        var w = t.begin("card.restored");
        var x = try findCard(t.c, r, t.actor.owner, id);
        if (x.archivedAt == null) return;
        w.about(x);
        try w.homeBoard(x.boardId);
        const lists = try store.lists(t.c, r, x.boardId);
        if (withId(lists, x.listId) == null) {
            if (lists.len > 0) {
                x.listId = lists[0].id;
            } else {
                const l: m.List = .{ .id = try r.newId(), .boardId = x.boardId, .name = "To do", .color = "none", .cardLimit = 0, .collapsed = false, .position = try between(r, "", "") };
                try store.insertList(t.c, r, l);
                try w.set("list", l.id, l);
                x.listId = l.id;
            }
        }
        x.position = try t.cardPosition(x.listId, x.id, .{});
        x.archivedAt = null;
        try w.setCard(x);
        try store.updateCard(t.c, r, x);
        try w.history(x.id, null, "restored this card", .{});
        try w.save();
    }

    pub fn deleteCard(t: *Tx, id: []const u8) E!void {
        var w = t.begin("card.deleted");
        const x = try findCard(t.c, t.r, t.actor.owner, id);
        if (x.archivedAt == null) return t.r.fail(409, archive_first, .{});
        w.board = x.boardId;
        w.about(x);
        try w.gone("card", x.id);
        try w.tell("deleted this card", .{});
        try store.deleteCard(t.c, t.r, x.id);
        try w.save();
    }

    const Changed = struct { id: Id, comments: std.ArrayList(m.Comment) = .empty };

    fn changeOne(t: *Tx, change: m.CardChange, all: *std.ArrayList(Changed)) E!void {
        var id: ?Id = null;
        if (change.title != null or change.description != null or change.replace.len > 0) {
            id = (try t.updateCard(change.cardId, .{ .title = change.title, .description = change.description, .replace = change.replace })).id;
        }
        if (change.listId.len > 0 or change.after != null or change.first) {
            id = (try t.moveCard(change.cardId, change.listId, .{ .after = change.after, .first = change.first })).id;
        }
        var said: ?m.Comment = null;
        if (change.comment) |text| {
            said = try t.createComment(change.cardId, .{ .text = text });
            id = said.?.cardId;
        }
        const of = id orelse return t.r.fail(422, "Say what to change.", .{});
        const at = for (all.items) |*x| {
            if (eql(u8, x.id, of)) break x;
        } else blk: {
            try all.append(t.r.a, .{ .id = of });
            break :blk &all.items[all.items.len - 1];
        };
        if (said) |x| try at.comments.append(t.r.a, x);
    }

    pub fn updateCards(t: *Tx, all: []const m.CardChange) E![]m.ChangedCard {
        const r = t.r;
        var changed: std.ArrayList(Changed) = .empty;
        for (all) |change| t.changeOne(change, &changed) catch |e| {
            if (e != error.Known or r.status == 500 or all.len == 1) return e;
            return r.fail(r.status, "{s}: {s} No card was changed.", .{ change.cardId, r.message });
        };
        // A later change can be about the same card, so they are read at the end.
        const out = try r.a.alloc(m.ChangedCard, changed.items.len);
        for (changed.items, out) |x, *o| {
            const card = try store.card(t.c, r, t.actor.owner, x.id);
            const list = try store.list(t.c, r, t.actor.owner, card.listId);
            o.* = .{ .card = card, .listName = list.name, .comments = if (x.comments.items.len > 0) x.comments.items else null };
        }
        return out;
    }

    /// Puts a file on a card, or takes it away.
    pub fn file(t: *Tx, card: Id, id: Id, name: []const u8, a: ?m.Attachment) E!void {
        var w = t.begin(if (a != null) "attachment.created" else "attachment.deleted");
        var x = try w.activeCard(card);
        if (a) |v| {
            x.attachments += 1;
            try w.set("attachment", id, v);
        } else {
            x.attachments -= 1;
            try w.gone("attachment", id);
        }
        try w.setCard(x);
        try store.updateCard(t.c, t.r, x);
        try w.history(x.id, null, "{s} {s}", .{ if (a != null) "attached" else "removed", try rules.short(t.r.a, name) });
        try w.save();
    }

    // Checklists

    /// Adds a checklist with its items, or nothing when one can't be saved.
    pub fn createFullChecklist(t: *Tx, card: []const u8, name: []const u8, texts: []const []const u8) E!m.FullChecklist {
        const r = t.r;
        // Everybody else's changes wait for it.
        if (texts.len > 100) return r.fail(422, "Give at most 100 items. Add the others one by one afterwards.", .{});
        const k = try t.createChecklist(card, .{ .name = name });
        const items = try r.a.alloc(m.Item, texts.len);
        for (texts, items, 1..) |text, *i, n| i.* = t.createItem(k.id, .{ .text = text }) catch |e| {
            if (e != error.Known or r.status == 500) return e;
            return r.fail(r.status, "Item {d}: {s} The checklist was not added.", .{ n, r.message });
        };
        return .{ .checklist = k, .items = items };
    }

    pub fn createChecklist(t: *Tx, card: []const u8, n: m.NewChecklist) E!m.Checklist {
        const r = t.r;
        const id = try r.orNew(n.id);
        const name = try r.line("The checklist name", n.name, rules.max_name);
        var w = t.begin("checklist.created");
        const x = try w.activeCard(card);
        const others = try store.checklists(t.c, r, x.id);
        const k: m.Checklist = .{ .id = id, .cardId = x.id, .name = name, .position = try between(r, if (others.len > 0) others[others.len - 1].position else "", "") };
        try store.insertChecklist(t.c, r, k);
        try w.set("checklist", k.id, k);
        try w.history(x.id, null, "added the checklist {s}", .{try rules.short(r.a, k.name)});
        try w.save();
        return k;
    }

    pub fn renameChecklist(t: *Tx, id: Id, n: m.Name) E!m.Checklist {
        const r = t.r;
        const name = try r.line("The checklist name", n.name, rules.max_name);
        var w = t.begin("checklist.updated");
        var k = try store.checklist(t.c, r, t.actor.owner, id);
        _ = try w.activeCard(k.cardId);
        if (eql(u8, k.name, name)) return k;
        const was = k.name;
        k.name = name;
        try w.set("checklist", k.id, k);
        try store.updateChecklist(t.c, r, k);
        try w.history(k.cardId, null, "renamed the checklist {s} to {s}", .{ try rules.short(r.a, was), try rules.short(r.a, k.name) });
        try w.save();
        return k;
    }

    pub fn deleteChecklist(t: *Tx, id: Id) E!void {
        const r = t.r;
        var w = t.begin("checklist.deleted");
        const k = try store.checklist(t.c, r, t.actor.owner, id);
        const x = try w.activeCard(k.cardId);
        try store.deleteChecklist(t.c, r, k.id);
        try w.gone("checklist", k.id);
        try w.recount(x);
        try w.history(x.id, null, "removed the checklist {s}", .{try rules.short(r.a, k.name)});
        try w.save();
    }

    pub fn createItem(t: *Tx, checklist: Id, n: m.NewText) E!m.Item {
        const r = t.r;
        const id = try r.orNew(n.id);
        const text = try r.line("The item", n.text, rules.max_item);
        var w = t.begin("item.created");
        const k = try store.checklist(t.c, r, t.actor.owner, checklist);
        const x = try w.activeCard(k.cardId);
        var last: []const u8 = "";
        // They are in order.
        for (try store.items(t.c, r, x.id)) |i| if (eql(u8, i.checklistId, k.id)) {
            last = i.position;
        };
        const i: m.Item = .{ .id = id, .checklistId = k.id, .cardId = x.id, .text = text, .done = false, .position = try between(r, last, "") };
        try store.insertItem(t.c, r, i);
        try w.set("item", i.id, i);
        try w.recount(x);
        try w.history(x.id, null, "added “{s}” to {s}", .{ try rules.short(r.a, i.text), try rules.short(r.a, k.name) });
        try w.save();
        return i;
    }

    pub fn updateItem(t: *Tx, id: Id, p: m.ItemPatch) E!m.Item {
        const r = t.r;
        var w = t.begin("item.updated");
        var i = try store.item(t.c, r, t.actor.owner, id);
        const x = try w.activeCard(i.cardId);
        const was = i;
        if (p.text) |text| i.text = try r.line("The item", text, rules.max_item);
        i.done = p.done orelse was.done;
        if (same(i, was)) return i;
        try store.updateItem(t.c, r, i);
        try w.set("item", i.id, i);
        try w.recount(x);
        const text = try rules.short(r.a, i.text);
        if (!eql(u8, i.text, was.text)) try w.history(x.id, null, "changed the item “{s}” to “{s}”", .{ try rules.short(r.a, was.text), text });
        if (i.done != was.done) try w.history(x.id, null, "{s} “{s}”", .{ if (i.done) "ticked" else "unticked", text });
        try w.save();
        return i;
    }

    pub fn deleteItem(t: *Tx, id: Id) E!void {
        const r = t.r;
        var w = t.begin("item.deleted");
        const i = try store.item(t.c, r, t.actor.owner, id);
        const x = try w.activeCard(i.cardId);
        try store.deleteItem(t.c, r, i.id);
        try w.gone("item", i.id);
        try w.recount(x);
        try w.history(x.id, null, "removed the item “{s}”", .{try rules.short(r.a, i.text)});
        try w.save();
    }

    // Comments

    pub fn createComment(t: *Tx, card: []const u8, n: m.NewText) E!m.Comment {
        const r = t.r;
        const id = try r.orNew(n.id);
        const text = try r.comment(n.text);
        var w = t.begin("comment.created");
        var x = try w.activeCard(card);
        const said: m.Comment = .{ .id = id, .cardId = x.id, .author = t.actor.ref(), .text = text, .createdAt = r.now() };
        try store.insertComment(t.c, r, said);
        x.comments += 1;
        w.comment = said.id;
        w.excerpt = try rules.excerpt(r.a, said.text);
        try w.set("comment", said.id, said);
        try w.setCard(x);
        try store.updateCard(t.c, r, x);
        try w.history(x.id, null, "commented", .{});
        try w.save();
        return said;
    }

    /// How history names whose comment it was.
    fn by(r: R, a: m.ActorRef) E![]const u8 {
        return if (a.automated) r.print(" by {s}", .{a.name}) else "";
    }

    pub fn updateComment(t: *Tx, id: Id, n: m.Text) E!m.Comment {
        const r = t.r;
        const text = try r.comment(n.text);
        var w = t.begin("comment.updated");
        var said = try store.comment(t.c, r, t.actor.owner, id);
        _ = try w.activeCard(said.cardId);
        if (eql(u8, said.text, text)) return said;
        said.text = text;
        said.editedAt = r.now();
        w.comment = said.id;
        w.excerpt = try rules.excerpt(r.a, said.text);
        try w.set("comment", said.id, said);
        try store.updateComment(t.c, r, said);
        try w.history(said.cardId, null, "edited a comment{s}", .{try by(r, said.author)});
        try w.save();
        return said;
    }

    pub fn deleteComment(t: *Tx, id: Id) E!void {
        const r = t.r;
        var w = t.begin("comment.deleted");
        const said = try store.comment(t.c, r, t.actor.owner, id);
        var x = try w.activeCard(said.cardId);
        try store.deleteComment(t.c, r, said.id);
        x.comments -= 1;
        w.comment = said.id;
        try w.gone("comment", said.id);
        try w.setCard(x);
        try store.updateCard(t.c, r, x);
        try w.history(x.id, null, "deleted a comment{s}", .{try by(r, said.author)});
        try w.save();
    }
};

fn replaced(r: R, text: []const u8, change: m.Replacement) E![]const u8 {
    if (change.old.len == 0) return r.fail(422, "Say which text to replace.", .{});
    const old = try rules.short(r.a, change.old);
    return switch (std.mem.count(u8, text, change.old)) {
        0 => r.fail(409, "The description doesn’t have the text “{s}”. It may have changed, so read the card again.", .{old}),
        1 => std.mem.replaceOwned(u8, r.a, text, change.old, change.new),
        else => |n| r.fail(409, "The description has the text “{s}” {d} times. Give more of the text around it.", .{ old, n }),
    };
}

/// What to read of a board besides the front of its cards.
pub const Part = struct { lists: []const []const u8 = &.{}, descriptions: bool = false, comments: bool = false };

fn readBoard(c: C, r: R, owner: Id, id: []const u8, p: Part) E!m.BoardView {
    const b = try findBoard(c, r, owner, id);
    var v: m.BoardView = .{ .seq = try store.lastSeq(c, r, owner), .board = b, .lists = try store.lists(c, r, b.id), .cards = try store.cards(c, r, b.id) };
    if (p.lists.len > 0) {
        var chosen: std.ArrayList(m.List) = .empty;
        for (p.lists) |name| {
            const l = try pickList(r, v.lists, name);
            if (withId(chosen.items, l.id) == null) try chosen.append(r.a, l);
        }
        var cards: std.ArrayList(m.Card) = .empty;
        for (v.cards) |x| if (withId(chosen.items, x.listId) != null) try cards.append(r.a, x);
        v.lists = chosen.items;
        v.cards = cards.items;
    }
    var descriptions: std.ArrayList(m.Description) = .empty;
    var comments: std.ArrayList(m.Comment) = .empty;
    for (v.lists) |l| {
        if (p.descriptions) try descriptions.appendSlice(r.a, try store.descriptions(c, r, l.id));
        if (p.comments) try comments.appendSlice(r.a, try store.listComments(c, r, l.id));
    }
    if (descriptions.items.len > 0) v.descriptions = descriptions.items;
    if (comments.items.len > 0) v.comments = comments.items;
    return v;
}

fn readCard(c: C, r: R, owner: Id, id: []const u8) E!m.CardView {
    const x = try findCard(c, r, owner, id);
    return .{
        .seq = try store.lastSeq(c, r, owner),
        .card = x,
        .listName = (try store.list(c, r, owner, x.listId)).name,
        .description = try store.description(c, r, x.id),
        .checklists = try store.checklists(c, r, x.id),
        .items = try store.items(c, r, x.id),
        .comments = try store.comments(c, r, x.id),
        .history = try store.history(c, r, x.id, null),
        .attachments = try store.attachments(c, r, x.id),
    };
}

/// What a page starts with, besides who is looking.
pub const Start = struct {
    seq: i64,
    boards: ?[]const m.BoardSummary = null,
    board: ?m.BoardView = null,
    card: ?m.CardView = null,
};

/// The result of a change, and the last event that came of it.
pub fn Done(comptime T: type) type {
    return struct { value: T, seq: i64 };
}

fn Result(comptime f: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(f)).@"fn".return_type.?).error_union.payload;
}

pub const Boards = struct {
    db: store.Db,
    hub: live.Hub,

    /// Runs one of the changes above in a transaction, and tells who follows.
    pub fn change(b: *Boards, r: R, actor: Actor, client: []const u8, comptime f: anytype, args: anytype) E!Done(Result(f)) {
        b.db.writing.lockUncancelable(r.io);
        defer b.db.writing.unlock(r.io);
        const c = &b.db.writer;
        try c.change(r);
        var t: Tx = .{ .c = c, .r = r, .actor = actor, .client = client };
        const value = value: {
            errdefer b.undo(r);
            const value = try @call(.auto, f, .{&t} ++ args);
            if (t.recheck) try store.askToCheck(c, r);
            try c.commit(r);
            break :value value;
        };
        // Still under the lock, so events are told in order.
        for (t.said.items) |s| b.hub.tell(r.io, try live.Said.make(b.hub.gpa, s.seq, s.board, s.hidden, s.payload));
        if (t.recheck) b.hub.recheck(r.io);
        return .{ .value = value, .seq = if (t.said.getLastOrNull()) |s| s.seq else 0 };
    }

    /// A change that isn't made by somebody who is known already.
    pub fn write(b: *Boards, r: R, comptime f: anytype, args: anytype) E!Result(f) {
        return (try b.change(r, .{ .owner = "" }, "", f, args)).value;
    }

    fn undo(b: *Boards, r: R) void {
        // What went wrong before is what to show.
        const status, const message = .{ r.status, r.message };
        b.db.writer.undo(r) catch {};
        r.status, r.message = .{ status, message };
    }

    pub fn boards(b: *Boards, r: R, a: Actor) E![]m.BoardSummary {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.boards(c, r, a.owner);
    }

    pub fn board(b: *Boards, r: R, a: Actor, id: []const u8, p: Part) E!m.BoardView {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return readBoard(c, r, a.owner, id, p);
    }

    pub fn card(b: *Boards, r: R, a: Actor, id: []const u8) E!m.CardView {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return readCard(c, r, a.owner, id);
    }

    /// The ID of a card, unless it can't be changed.
    pub fn checkCard(b: *Boards, r: R, a: Actor, name: []const u8) E!Id {
        try a.mayChange(r);
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        var t: Tx = .{ .c = c, .r = r, .actor = a, .client = "" };
        var w = t.begin("");
        return (try w.activeCard(name)).id;
    }

    pub fn history(b: *Boards, r: R, a: Actor, id: []const u8, before: ?Id) E![]m.HistoryEntry {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.history(c, r, (try findCard(c, r, a.owner, id)).id, before);
    }

    pub fn previousDescription(b: *Boards, r: R, a: Actor, entry: Id) E!m.Description {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.previousDescription(c, r, a.owner, entry);
    }

    /// The latest 50 things in the archive, before a time if there is one.
    pub fn archived(b: *Boards, r: R, a: Actor, kind: []const u8, before: ?m.Time) E![]m.Archived {
        if (kind.len > 0 and std.meta.stringToEnum(enum { card, list, board }, kind) == null) return r.fail(422, "The type must be one of: card, list, board.", .{});
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.archived(c, r, a.owner, kind, before orelse .{ .us = r.now().us + 3_600_000_000 }, 50);
    }

    /// The newest 500 events of a board, in order.
    pub fn activity(b: *Boards, r: R, a: Actor, id: []const u8, unseen: bool, after: i64, before: i64) E!m.Activity {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const on = (try findBoard(c, r, a.owner, id)).id;
        const seq = try store.lastSeq(c, r, a.owner);
        const rows = if (unseen) try store.eventsUnseen(c, r, a.owner, on, 500) else try store.eventsTold(c, r, a.owner, on, after, if (before == 0) std.math.maxInt(i64) else before, 500);
        const events = try r.a.alloc(m.Raw, rows.len);
        // Without what changed, which is an empty list then.
        for (rows, 1..) |row, i| events[rows.len - i] = .{ .text = try r.print("{s},\"changes\":[]}}", .{row[0 .. row.len - 1]}) };
        return .{ .seq = seq, .events = events };
    }

    pub fn findCards(b: *Boards, r: R, a: Actor, on: []const u8, text: []const u8) E!m.Found {
        const small = try rules.lower(r.a, try r.line("The text to find", text, rules.max_name));
        var words: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, small, ' ');
        while (it.next()) |w| try words.append(r.a, w);
        if (words.items.len > 10) return r.fail(422, "Use at most 10 words.", .{});
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const id: ?Id = if (on.len > 0) (try findBoard(c, r, a.owner, on)).id else null;
        const cards = try store.findCards(c, r, a.owner, id, try rules.json(r.a, words.items), 26);
        return .{ .cards = cards[0..@min(cards.len, 25)], .more = cards.len > 25 };
    }

    /// What a page shows: the start, a board or a card, by the code in its address.
    pub fn start(b: *Boards, r: R, a: Actor, path: []const u8) E!Start {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        var s: Start = .{ .seq = try store.lastSeq(c, r, a.owner) };
        if (eql(u8, path, "/")) {
            const all = try store.boards(c, r, a.owner);
            if (all.len > 0) s.boards = all;
        } else if (std.mem.cutPrefix(u8, path, "/b/")) |code| {
            const upper = try rules.upper(r.a, code);
            if (rules.isBoardCode(upper)) {
                s.board = try readBoard(c, r, a.owner, code, .{});
            } else if (rules.cardCode(upper) != null) {
                s.card = try readCard(c, r, a.owner, code);
                s.board = try readBoard(c, r, a.owner, s.card.?.card.boardId, .{});
            } else return r.fail(404, "There is nothing at this address.", .{});
        }
        return s;
    }
};
