//! What can be done to boards, and what follows from it. Every change, its history and its event
//! are saved together.
const std = @import("std");
const m = @import("model.zig");
const rules = @import("rules.zig");
const store = @import("store.zig");
const live = @import("live.zig");
const search = @import("search.zig");
const signs = @import("signs.zig");
const storage = @import("storage.zig");
const titles = @import("outside").titles;
const labels = @import("labels.zig");
const views = @import("views.zig");
const url = @import("address").url;
const R = *rules.Request;
const C = *store.Connection;
const E = rules.Request.Error;
const Id = m.Id;
const eql = std.mem.eql;

/// Who makes a change: a person, or one of their agents or scripts.
pub const Actor = struct {
    /// The person who owns the install, or the team they are in.
    owner: Id,
    /// Who it is, or whose agent or script. It decides which boards there are.
    person: Id = "",
    person_name: []const u8 = "",
    agent: ?Id = null,
    name: []const u8 = "Owner",
    color: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    picture: ?[]const u8 = null,
    read_only: bool = false,

    pub fn of(p: store.Person) Actor {
        return .{ .owner = p.owner, .person = p.ref.id, .person_name = p.ref.name, .name = p.ref.name, .color = p.ref.color, .picture = p.ref.picture };
    }

    /// Refuses agents that can only read.
    pub fn mayChange(a: Actor, r: R) E!void {
        if (a.read_only) return r.fail(403, "You have read-only access, so you can’t change anything. Whoever connected you can change that in Settings, under “Agents and scripts”.", .{});
    }

    pub fn automated(a: Actor) bool {
        return a.agent != null;
    }
    fn ref(a: Actor) m.ActorRef {
        return .{ .name = a.name, .automated = a.automated(), .personId = some(a.person), .@"for" = if (a.automated()) some(a.person_name) else null, .agentId = a.agent, .color = a.color, .icon = a.icon, .picture = a.picture };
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

/// The ID of a board that the actor is on.
pub fn boardSeen(c: C, r: R, a: Actor, name: []const u8) E!Id {
    return (try findBoard(c, r, a, name)).board.id;
}

/// A board, and what the actor may do there. When they aren't on it, it is as if there is none.
fn findBoard(c: C, r: R, a: Actor, name: []const u8) E!store.Seen {
    var b = try store.board(c, r, a.person, try boardId(c, r, a.owner, name));
    if (a.read_only) b.role = .read;
    return b;
}

fn cardId(c: C, r: R, owner: Id, name: []const u8) E!Id {
    if (try rules.parseId(r.a, name)) |id| return id;
    const code, const number = rules.cardCode(try rules.upper(r.a, name)) orelse return r.fail(422, "\"{s}\" is not a valid ID or code.", .{name});
    return store.cardByCode(c, r, owner, code, number);
}

fn findCard(c: C, r: R, a: Actor, name: []const u8) E!m.Card {
    return store.card(c, r, a.person, try cardId(c, r, a.owner, name));
}

fn withId(all: []const m.List, id: Id) ?usize {
    return for (all, 0..) |l, i| {
        if (eql(u8, l.id, id)) break i;
    } else null;
}

fn boardWithId(all: []const m.BoardSummary, id: Id) ?usize {
    return for (all, 0..) |b, i| {
        if (eql(u8, b.id, id)) break i;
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
    /// What somebody has to be on the board, and what they are, once that is checked.
    needs: m.Role = .write,
    role: ?m.Role = null,
    /// Who gets to know, when that isn't everyone on the board.
    to: []const Id = &.{},
    board: Id = "",
    card: ?m.Card = null,
    list: Id = "",
    from: ?m.ListRef = null,
    /// Who a card was given to.
    assignee: ?m.ActorRef = null,
    comment: Id = "",
    excerpt: []const u8 = "",
    did: std.ArrayList([]const u8) = .empty,
    changes: std.ArrayList(m.Change) = .empty,
    seen: ?m.Seen = null,
    /// Bytes that were saved and aren't in the changes.
    unsaid: usize = 0,
    /// Whether it also works when the team has no room left.
    always: bool = false,
    /// Whether the card only leaves the board, so what earlier events say about it stays.
    leaves: bool = false,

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

    /// Leaves the cards of somebody who goes with nobody. as is a person who still sees the board.
    fn takeBack(w: *Write, as: Id, a: m.ActorRef) E!void {
        const t = w.t;
        for (try store.assignedCards(t.c, t.r, w.board, a)) |id| {
            var x = try store.card(t.c, t.r, as, id);
            const h: m.HistoryEntry = .{ .id = try t.r.newId(), .cardId = x.id, .actor = t.actor.ref(), .text = try t.assigned(x.assignee, null), .at = t.r.now() };
            x.assignee, x.assignedAt = .{ null, null };
            try store.updateCard(t.c, t.r, x);
            try store.insertHistory(t.c, t.r, h, null);
            try w.set("card", x.id, x);
            try w.set("history", h.id, h);
        }
    }

    /// Keeps what the event holds texts of, so that forget finds it.
    fn things(w: *Write, seq: i64) E!void {
        const a = w.t.r.a;
        var ids: std.ArrayList(Id) = .empty;
        if (w.card) |x| try ids.append(a, x.id);
        for (w.changes.items) |x| if (x.holds() and !among(ids.items, x.id)) try ids.append(a, x.id);
        if (ids.items.len > 0) try store.insertEventThings(w.t.c, w.t.r, w.t.actor.owner, seq, try rules.json(a, ids.items));
    }

    /// Takes the values and texts of what is deleted out of the events before, so that nobody can read them
    /// back.
    fn forget(w: *Write, seq: i64) E!void {
        if (w.leaves) return;
        const t = w.t;
        var ids: std.ArrayList(Id) = .empty;
        for (w.changes.items) |x| if (x.gone()) try ids.append(t.r.a, x.id);
        if (ids.items.len == 0) return;
        const all = try store.eventsAbout(t.c, t.r, t.actor.owner, seq, try rules.json(t.r.a, ids.items));
        // One at a time, because some can be large.
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        for (all) |n| {
            _ = arena.reset(.{ .retain_with_limit = 1 << 20 });
            var r: rules.Request = .{ .io = t.r.io, .a = arena.allocator() };
            store.changeEvent(t.c, &r, t.actor.owner, n, ids.items) catch |e| return if (e == error.OutOfMemory) e else t.r.internal("event {d} still has what was deleted", .{n});
        }
    }

    /// Whether there has to be room for it. Deleting is how a team makes some, and only what is archived can be
    /// deleted. Taking somebody off a board always works too.
    fn needsRoom(w: *const Write) bool {
        if (w.always or w.changes.items.len == 0 or std.mem.endsWith(u8, w.type, ".archived")) return false;
        return for (w.changes.items) |x| {
            if (x.value == null) break false;
        } else true;
    }

    /// How much it adds to the database at most, without the event itself. It has everything that changed, also
    /// the lines of the history.
    fn size(w: *const Write) i64 {
        var n: usize = 0;
        for (w.changes.items) |x| n += storage.row + if (x.value) |v| v.text.len else 0;
        return @intCast(n);
    }

    /// Saves the event, and what to publish. One that changes nothing publishes nothing.
    pub fn save(w: *Write) E!void {
        if (w.changes.items.len == 0 and w.seen == null) return;
        const t = w.t;
        if (w.needsRoom()) try t.b.text.add(t.r, t.actor.owner, w.size() + @as(i64, @intCast(w.unsaid)), t.c, textSize);
        const seq = try store.nextSeq(t.c, t.r, t.actor.owner);
        const at = t.r.now();
        if (w.board.len > 0 and w.role == null) return t.r.internal("{s} didn't check who may change the board", .{w.type});
        var e: m.Event = .{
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
            .assignee = w.assignee,
            .commentId = some(w.comment),
            .excerpt = some(w.excerpt),
            .client = some(t.client),
            .seen = w.seen,
            .changes = w.changes.items,
        };
        const payload = try rules.json(t.r.a, e);
        // It is needed until the change is saved, which is after the caller is done.
        e.to = if (w.to.len > 0) try t.r.a.dupe(Id, w.to) else null;
        try store.insertEvent(t.c, t.r, t.actor.owner, seq, if (w.to.len > 0) try rules.json(t.r.a, e) else payload, at);
        try w.things(seq);
        try w.forget(seq);
        // The names, titles, and excerpt around the changes are short.
        try t.b.events.added(t.r, t.actor.owner, w.size() + 5 * storage.row, t.c, trimEvents);
        // The one who did it needs no telling, on any device. What their agents and scripts did, they do
        // want to know.
        if (w.board.len > 0 and w.did.items.len > 0 and w.to.len == 0)
            try store.insertUnseen(t.c, t.r, t.actor.owner, seq, w.board, if (t.actor.automated() or t.actor.person.len == 0) nobody else t.actor.person);
        try t.said.append(t.r.a, .{ .about = try .of(t.r.a, t.actor.owner, e), .payload = payload, .happened = try .of(t.r.a, e) });
        // The caller waits for this one in their live stream, so it has to get there.
        if (w.to.len == 0 or among(w.to, t.actor.person)) t.seq = seq;
    }

    // What a change is about, which can't be archived.

    /// Finds the board that changes, and refuses when the actor may not do this there.
    fn enter(w: *Write, name: []const u8) E!m.Board {
        const b = try findBoard(w.t.c, w.t.r, w.t.actor, name);
        if (!b.role.includes(w.needs)) return if (b.role == .read)
            w.t.r.fail(403, "You can only look at this board. One of its admins can change that.", .{})
        else
            w.t.r.fail(403, "Only an admin of this board can do that.", .{});
        w.board = b.board.id;
        w.role = b.role;
        return b.board;
    }

    fn activeBoard(w: *Write, name: []const u8) E!m.Board {
        const b = try w.enter(name);
        if (b.archivedAt != null) return w.t.r.fail(409, "This board is archived. Restore it first.", .{});
        return b;
    }

    fn saveViews(w: *Write, b: *m.Board, all: []const m.View) E!void {
        b.views = .{ .text = try rules.json(w.t.r.a, all) };
        try w.set("board", b.id, b.*);
        try store.updateBoard(w.t.c, w.t.r, b.*);
        try w.save();
    }

    fn homeBoard(w: *Write, id: Id) E!void {
        const b = try w.enter(id);
        if (b.archivedAt != null) return w.t.r.fail(409, "Restore its board first.", .{});
    }

    fn activeList(w: *Write, id: Id) E!m.List {
        const l = try store.list(w.t.c, w.t.r, w.t.actor.person, id);
        if (l.archivedAt != null) return w.t.r.fail(409, "This list is archived. Restore it first.", .{});
        _ = try w.activeBoard(l.boardId);
        return l;
    }

    fn activeCard(w: *Write, name: []const u8) E!m.Card {
        const x = try findCard(w.t.c, w.t.r, w.t.actor, name);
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

fn textSize(c: C, r: R, owner: Id) E!i64 {
    return store.teamText(c, r, owner, storage.row);
}

fn trimEvents(c: C, r: R, owner: Id, most: i64) E!i64 {
    return store.trimEvents(c, r, owner, most, storage.row);
}

fn some(s: []const u8) ?[]const u8 {
    return if (s.len > 0) s else null;
}

/// No person has this ID.
const nobody = "00000000-0000-0000-0000-000000000000";

pub fn among(all: []const Id, id: Id) bool {
    return for (all) |x| {
        if (eql(u8, x, id)) break true;
    } else false;
}

const Told = struct { about: live.About, payload: []const u8, happened: signs.Happened };

/// A transaction that changes things, for one actor.
pub const Tx = struct {
    b: *Boards,
    c: C,
    r: R,
    actor: Actor,
    client: []const u8,
    said: std.ArrayList(Told) = .empty,
    /// The last event that the actor gets too.
    seq: i64 = 0,
    /// Whether somebody may have lost access.
    recheck: bool = false,

    pub fn begin(t: *Tx, event: []const u8) Write {
        return .{ .t = t, .type = event };
    }

    /// A change that only an admin of the board may make.
    fn manage(t: *Tx, event: []const u8) Write {
        return .{ .t = t, .type = event, .needs = .admin };
    }

    /// The position for a card placed in a list. The card itself is ignored when it is there.
    fn cardPosition(t: *Tx, list: Id, card: Id, p: m.Placement) E![]const u8 {
        const c, const r = .{ t.c, t.r };
        try checkPlace(r, p);
        if (p.after) |after| {
            const wrong = "The card to place it after isn’t in that list.";
            const prev = findCard(c, r, t.actor, after) catch |e| {
                return if (e == error.Known and r.status == 404) r.fail(422, wrong, .{}) else e;
            };
            if (!eql(u8, prev.listId, list) or prev.archivedAt != null or eql(u8, prev.id, card)) return r.fail(422, wrong, .{});
            return between(r, prev.position, try store.positionAfter(c, r, list, prev.position, card));
        }
        if (p.first) return between(r, "", try store.positionAfter(c, r, list, "", card));
        return between(r, try store.lastPosition(c, r, list, card), "");
    }

    // Boards

    /// Refuses a chosen ID when something of what had it before is still kept. Otherwise the history of a
    /// deleted board, or the files of a deleted card, would turn up in the new one.
    fn unused(r: R, leftovers: bool) E!void {
        if (leftovers) return r.fail(409, "That ID was used before. Choose another one.", .{});
    }

    pub fn createBoard(t: *Tx, n: m.NewBoard) E!m.Board {
        const c, const r, const owner = .{ t.c, t.r, t.actor.owner };
        const lists = n.lists orelse &[_][]const u8{ "To do", "Doing", "Done" };
        if (n.listIds.len > 0 and n.listIds.len != lists.len) return r.fail(422, "Give one ID for each list.", .{});
        const name = try r.line("The board name", n.name, rules.max_name);
        const colors = std.enums.values(m.BoardColor);
        const color = n.color orelse colors[(try store.boards(c, r, t.actor.person, false)).len % colors.len];
        const code = if (n.code.len > 0) try rules.upper(r.a, rules.trim(n.code)) else try rules.freeCode(r.a, name, try store.codes(c, r, owner));
        if (!rules.isBoardCode(code)) return r.fail(422, "The code needs 2 to 10 letters and digits, and starts with a letter.", .{});
        // They may have left while this waited.
        if (try store.findPerson(c, r, t.actor.person) == null) return r.fail(401, "Sign in first.", .{});
        const b: m.Board = .{ .id = try r.orNew(n.id), .code = code, .name = name, .color = @tagName(color), .createdAt = r.now() };
        var w = t.begin("board.created");
        w.board = b.id;
        w.role = .admin;
        try store.insertBoard(c, r, owner, b);
        if (n.id != null) try unused(r, try store.boardLeftovers(c, r, owner, b.id));
        try store.setBoardPerson(c, r, b.id, t.actor.person, .admin);
        try t.claim(b.id, b.code);
        try w.set("board", b.id, b);
        var position: []const u8 = "";
        for (lists, 0..) |list, i| {
            const done = n.lists == null and i == lists.len - 1;
            position = try between(r, position, "");
            const l: m.List = .{
                .id = try r.orNew(if (n.listIds.len > 0) n.listIds[i] else null),
                .boardId = b.id,
                .name = try r.line("The list name", list, rules.max_name),
                .color = "none",
                .cardLimit = 0,
                // Done only gets longer.
                .showLast = if (done) 20 else 0,
                .done = done,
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
        var w = t.manage("board.archived");
        var b = try w.activeBoard(id);
        b.archivedAt = t.r.now();
        try w.tell("archived this board", .{});
        try w.set("board", b.id, b);
        try store.updateBoard(t.c, t.r, b);
        try w.save();
    }

    pub fn restoreBoard(t: *Tx, id: []const u8) E!void {
        var w = t.manage("board.restored");
        var b = try w.enter(id);
        if (b.archivedAt == null) return;
        b.archivedAt = null;
        try w.tell("restored this board", .{});
        try w.set("board", b.id, b);
        try store.updateBoard(t.c, t.r, b);
        try w.save();
    }

    pub fn deleteBoard(t: *Tx, id: []const u8) E!void {
        var w = t.manage("board.deleted");
        const b = try w.enter(id);
        if (b.archivedAt == null) return t.r.fail(409, archive_first, .{});
        // Afterwards, nobody is on it.
        const people = try store.boardPeople(t.c, t.r, b.id);
        const to = try t.r.a.alloc(Id, people.len);
        for (people, to) |p, *x| x.* = p.id;
        w.to = to;
        try w.gone("board", b.id);
        try store.deleteBoard(t.c, t.r, b.id);
        try w.save();
    }

    pub fn updateBoard(t: *Tx, id: []const u8, p: m.BoardPatch) E!m.Board {
        const r = t.r;
        var w = t.manage("board.updated");
        var b = try w.activeBoard(id);
        const was = b;
        if (p.name) |name| b.name = try r.line("The board name", name, rules.max_name);
        if (p.code) |code| {
            b.code = try rules.upper(r.a, rules.trim(code));
            if (!rules.isBoardCode(b.code)) return r.fail(422, "The code needs 2 to 10 letters and digits, and starts with a letter.", .{});
            try t.claim(b.id, b.code);
        }
        if (p.color) |color| b.color = @tagName(color);
        if (p.cardFront) |front| b.cardFront = try rules.cardFront(r.a, front) orelse return r.fail(422, "Give each of description, checklist, comments, attachments, and due once, in the order to show them, with a minus before those to hide.", .{});
        if (p.dueSoon) |days| {
            if (days < 1 or days > rules.max_due_soon) return r.fail(422, "Soon can be 1 to {d} days ahead.", .{rules.max_due_soon});
            b.dueSoon = days;
        }
        if (p.labelPlace) |at| b.labelPlace = @tagName(at);
        if (same(b, was)) return b;
        if (!eql(u8, b.name, was.name)) try w.tell("renamed this board from “{s}”", .{try rules.short(r.a, was.name)});
        if (!eql(u8, b.code, was.code)) try w.tell("changed the code of this board from {s} to {s}", .{ was.code, b.code });
        if (!eql(u8, b.color, was.color)) try w.tell("changed the color of this board", .{});
        if (!eql(u8, b.cardFront, was.cardFront) or !eql(u8, b.labelPlace, was.labelPlace)) try w.tell("changed what cards show on this board", .{});
        if (b.dueSoon != was.dueSoon) try w.tell("changed due soon to {d} day{s} on this board", .{ b.dueSoon, if (b.dueSoon == 1) "" else "s" });
        try w.set("board", b.id, b);
        try store.updateBoard(t.c, r, b);
        try w.save();
        return b;
    }

    // Labels

    const Relabeled = struct { now: ?m.Raw, did: []const []const u8 };

    /// The labels of a card on a board once some are added and removed, and what to say about it. One that
    /// the board has is written the same again. The board gets a color for each new name, if it can the one
    /// it has in `from`.
    fn labeled(t: *Tx, on: Id, was: ?m.Raw, add: []const []const u8, remove: []const []const u8, from: []const m.LabelColors) E!Relabeled {
        const c, const r = .{ t.c, t.r };
        if (add.len > labels.most or remove.len > labels.most) return r.fail(422, "A card can have at most {d} labels.", .{labels.most});
        var now: std.ArrayList([]const u8) = .empty;
        try now.appendSlice(r.a, try labels.list(r, was));
        var did: std.ArrayList([]const u8) = .empty;
        for (remove) |given| {
            const l = try labels.read(r, given);
            for (now.items, 0..) |x, i| {
                const has: labels.Label = .of(x);
                if (!try labels.same(r, has.name, l.name)) continue;
                if (l.value) |v| if (!try labels.same(r, has.value orelse "", v)) continue;
                try did.append(r.a, try r.print("removed the label {s}", .{x}));
                _ = now.orderedRemove(i);
                break;
            }
        }
        if (add.len > 0) {
            const used = try t.usedLabels(on);
            var b = (try store.board(c, r, t.actor.person, on)).board;
            var all: std.ArrayList(m.LabelColors) = .empty;
            try all.appendSlice(r.a, try labels.colors(r, b.labels));
            var fresh = false;
            for (add) |given| {
                var l = try labels.read(r, given);
                const known = for (all.items) |x| {
                    if (try labels.same(r, x.name, l.name)) break x;
                } else null;
                if (known) |x| l.name = x.name else {
                    if (!fresh) try t.unusedLabels(&all, used);
                    fresh = true;
                    if (all.items.len >= labels.names) return r.fail(422, "A board can have at most {d} labels.", .{labels.names});
                    const color = for (from) |x| {
                        if (!try labels.same(r, x.name, l.name)) continue;
                        break for (all.items) |y| {
                            if (y.color == x.color) break labels.next(all.items);
                        } else x.color;
                    } else labels.next(all.items);
                    try all.append(r.a, .{ .name = l.name, .color = color });
                }
                if (l.value) |v| for (used) |u| for (try labels.list(r, u.labels)) |x| {
                    const other: labels.Label = .of(x);
                    if (eql(u8, other.name, l.name) and try labels.same(r, other.value orelse "", v)) l.value = other.value;
                };
                const text = try l.text(r);
                const at = for (now.items, 0..) |x, i| {
                    if (try labels.same(r, labels.Label.of(x).name, l.name)) break i;
                } else null;
                if (at) |i| {
                    if (eql(u8, now.items[i], text)) continue;
                    try did.append(r.a, try r.print("changed the label {s} to {s}", .{ now.items[i], text }));
                    now.items[i] = text;
                } else {
                    try did.append(r.a, try r.print("added the label {s}", .{text}));
                    try now.append(r.a, text);
                }
            }
            if (now.items.len > labels.most) return r.fail(422, "A card can have at most {d} labels.", .{labels.most});
            if (fresh) {
                var w = t.begin("board.updated");
                _ = try w.activeBoard(on);
                b.labels = .{ .text = try rules.json(r.a, all.items) };
                try w.set("board", b.id, b);
                try store.updateBoard(c, r, b);
                try w.save();
            }
        }
        return .{ .now = try labels.column(r, now.items), .did = did.items };
    }

    fn usedLabels(t: *Tx, on: Id) E![]store.Labeled {
        return store.labels(t.c, t.r, on);
    }

    /// Takes out the names that no card has any more.
    fn unusedLabels(t: *Tx, all: *std.ArrayList(m.LabelColors), used: []const store.Labeled) E!void {
        var names: std.StringHashMapUnmanaged(void) = .empty;
        for (used) |u| for (try labels.list(t.r, u.labels)) |x| try names.put(t.r.a, labels.Label.of(x).name, {});
        var i = all.items.len;
        while (i > 0) {
            i -= 1;
            if (!names.contains(all.items[i].name)) _ = all.orderedRemove(i);
        }
    }

    /// Changes the color of a label, its name, or one of its values, on every card that has it.
    pub fn changeLabel(t: *Tx, id: []const u8, p: m.LabelPatch) E!m.Board {
        const c, const r = .{ t.c, t.r };
        var w = t.begin("board.updated");
        var b = try w.activeBoard(id);
        const used = try t.usedLabels(b.id);
        const colors = try r.a.dupe(m.LabelColors, try labels.colors(r, b.labels));
        const of = try r.line("The name of the label", p.name, labels.max);
        const x = for (colors) |*x| {
            if (try labels.same(r, x.name, of)) break x;
        } else return r.fail(404, "This board has no label “{s}”.", .{of});
        const was = x.name;
        if (p.color) |color| if (color != x.color) {
            x.color = color;
            try w.tell("changed the color of the label {s}", .{was});
        };
        var change: m.Relabel = .{ .name = was, .newName = was };
        if (p.newName) |given| {
            change.newName = try labels.named(r, given);
            for (colors) |*y| if (y != x and try labels.same(r, y.name, change.newName)) {
                // It can be one that no card has any more.
                var taken = false;
                var shown: i64 = 0;
                for (used) |u| for (try labels.list(r, u.labels)) |l| if (eql(u8, labels.Label.of(l).name, y.name)) {
                    taken = true;
                    shown += u.shown;
                };
                if (taken) return r.fail(409, "There already is a label “{s}”{s}.", .{ y.name, if (shown == 0) ", on a card in the archive" else "" });
                y.name = "";
            };
        }
        if (p.newValue) |given| {
            const value = try r.line("The value", p.value orelse return r.fail(422, "Say which value to change.", .{}), labels.max);
            change.newValue = try labels.valued(r, given);
            for (used) |u| for (try labels.list(r, u.labels)) |l| {
                const has: labels.Label = .of(l);
                const v = has.value orelse continue;
                if (!eql(u8, has.name, was)) continue;
                if (try labels.same(r, v, value)) change.value = v else if (try labels.same(r, v, change.newValue.?)) return r.fail(409, "There already is a value “{s}”.", .{v});
            };
            if (change.value == null) return r.fail(404, "The label “{s}” has no value “{s}”.", .{ was, value });
        }
        const renames = !eql(u8, change.newName, was);
        const revalues = change.value != null and !eql(u8, change.value.?, change.newValue.?);
        if (renames or revalues) {
            for (used) |u| {
                const all = try r.a.dupe([]const u8, try labels.list(r, u.labels));
                var changed = false;
                for (all) |*l| {
                    var has: labels.Label = .of(l.*);
                    if (!eql(u8, has.name, was)) continue;
                    if (revalues and eql(u8, has.value orelse "", change.value.?)) has.value = change.newValue else if (!renames) continue;
                    has.name = change.newName;
                    l.* = try has.text(r);
                    if (std.unicode.utf8CountCodepoints(l.*) catch 0 > labels.max) return r.fail(422, "The label can’t be longer than {d} characters.", .{labels.max});
                    changed = true;
                }
                if (changed) try store.relabel(c, r, b.id, u.labels, try labels.column(r, all));
            }
            x.name = change.newName;
            if (renames) try w.tell("renamed the label {s} to {s}", .{ was, x.name });
            if (revalues) try w.tell("renamed the label {s}:{s} to {s}:{s}", .{ x.name, change.value.?, x.name, change.newValue.? });
            try w.set("label", b.id, change);
            if (b.views.text.len > 2) {
                const all = try r.a.dupe(m.View, try views.list(r, b.views));
                try views.relabeled(r, all, change);
                b.views = .{ .text = try rules.json(r.a, all) };
            }
        }
        if (w.did.items.len == 0) return b;
        var kept: std.ArrayList(m.LabelColors) = .empty;
        for (colors) |y| if (y.name.len > 0) try kept.append(r.a, y);
        b.labels = .{ .text = try rules.json(r.a, kept.items) };
        try w.set("board", b.id, b);
        try store.updateBoard(c, r, b);
        try w.save();
        return b;
    }

    // Views

    /// Saves what a board can be filtered by, under a name. Sent again, it is the same one.
    pub fn createView(t: *Tx, board: []const u8, n: m.NewView) E!m.View {
        const r = t.r;
        const id = try r.orNew(n.id);
        var w = t.begin("board.updated");
        var b = try w.activeBoard(board);
        var all: std.ArrayList(m.View) = .empty;
        try all.appendSlice(r.a, try views.list(r, b.views));
        for (all.items) |v| if (eql(u8, v.id, id)) return v;
        if (all.items.len >= views.most) return r.fail(422, "A board can have at most {d} views.", .{views.most});
        const name = try views.named(r, all.items, null, n.name);
        var v: m.View = .{ .id = id, .name = name, .slug = try views.slug(r, all.items, null, name), .allLabels = n.allLabels };
        try t.filterBy(b, &v, .{ .labels = n.labels, .people = n.people, .due = n.due, .text = n.text });
        try all.append(r.a, v);
        try fewTexts(r, all.items);
        try w.tell("created the view “{s}”", .{name});
        try w.saveViews(&b, all.items);
        return v;
    }

    /// Changes the name of a view, what it filters by, or its place among the others.
    pub fn updateView(t: *Tx, board: []const u8, view: []const u8, p: m.ViewPatch) E!m.View {
        const r = t.r;
        try checkPlace(r, .{ .after = p.after, .first = p.first });
        var w = t.begin("board.updated");
        var b = try w.activeBoard(board);
        var all: std.ArrayList(m.View) = .empty;
        try all.appendSlice(r.a, try views.list(r, b.views));
        const i = try views.find(r, all.items, view);
        const was = all.items[i];
        var v = was;
        if (p.name) |given| {
            v.name = try views.named(r, all.items, i, given);
            if (!eql(u8, v.name, was.name)) {
                v.slug = try views.slug(r, all.items, i, v.name);
                try w.tell("renamed the view “{s}” to “{s}”", .{ was.name, v.name });
            }
        }
        if (p.labels != null or p.people != null or p.due != null or p.text != null or p.allLabels != null) {
            if (p.allLabels) |x| v.allLabels = x;
            try t.filterBy(b, &v, p);
            var same_name = was;
            same_name.name, same_name.slug = .{ v.name, v.slug };
            if (!eql(u8, try rules.json(r.a, same_name), try rules.json(r.a, v))) try w.tell("changed the view “{s}”", .{v.name});
        }
        var at = if (p.first) 0 else i;
        if (p.after) |after| {
            const j = try views.find(r, all.items, after);
            at = if (j < i) j + 1 else j;
        }
        _ = all.orderedRemove(i);
        try all.insert(r.a, at, v);
        if (p.text != null) try fewTexts(r, all.items);
        if (at == i and w.did.items.len == 0) return v;
        try w.saveViews(&b, all.items);
        return v;
    }

    pub fn deleteView(t: *Tx, board: []const u8, view: []const u8) E!void {
        var w = t.begin("board.updated");
        var b = try w.activeBoard(board);
        var all: std.ArrayList(m.View) = .empty;
        try all.appendSlice(t.r.a, try views.list(t.r, b.views));
        const v = all.orderedRemove(try views.find(t.r, all.items, view));
        try w.tell("deleted the view “{s}”", .{v.name});
        try w.saveViews(&b, all.items);
    }

    /// Puts in a view what it is to filter by. Labels are written as on the board, and people are kept by ID.
    fn filterBy(t: *Tx, b: m.Board, v: *m.View, p: m.ViewPatch) E!void {
        const r = t.r;
        const S = []const u8;
        if (p.labels) |given| {
            if (given.len > views.picks) return r.fail(422, "A view can have at most {d} labels.", .{views.picks});
            const names = try labels.colors(r, b.labels);
            const used = if (given.len > 0) try t.usedLabels(b.id) else &.{};
            var all: std.ArrayList(S) = .empty;
            for (given) |x| {
                var l = try labels.read(r, x);
                for (names) |n| {
                    if (try labels.same(r, n.name, l.name)) l.name = n.name;
                }
                if (l.value) |value| for (used) |u| for (try labels.list(r, u.labels)) |y| {
                    const other: labels.Label = .of(y);
                    if (eql(u8, other.name, l.name) and try labels.same(r, other.value orelse "", value)) l.value = other.value;
                };
                const text = try l.text(r);
                if (!among(all.items, text)) try all.append(r.a, text);
            }
            v.labels = all.items;
        }
        if (p.people) |given| {
            if (given.len > views.picks) return r.fail(422, "A view can have at most {d} people.", .{views.picks});
            var all: std.ArrayList(Id) = .empty;
            for (given) |x| {
                const small = try rules.lower(r.a, rules.trim(x));
                // Somebody may have left, and only they can choose an agent of somebody else.
                const id = if (eql(u8, small, views.me)) views.me else if (eql(u8, small, views.nobody)) views.nobody else try rules.parseId(r.a, x) orelse if (try t.somebody(b.id, x)) |a| a.key() else return r.fail(422, "The name of a person can’t be empty.", .{});
                if (!among(all.items, id)) try all.append(r.a, id);
            }
            v.people = all.items;
        }
        if (p.due) |given| v.due = if (given.len == 0) &.{} else if (std.mem.allEqual(m.Due, given, given[0])) given[0..1] else &.{ .late, .soon };
        if (p.text) |given| {
            v.text = try rules.joined(r.a, given);
            if (v.text.len > 0) _ = try search.split(r, v.text);
        }
        if (v.labels.len < 2) v.allLabels = false;
        if (v.labels.len + v.people.len + v.due.len + v.text.len == 0) return r.fail(422, "Say what the view filters by: labels, people, due, or text.", .{});
    }

    fn fewTexts(r: R, all: []const m.View) E!void {
        var n: usize = 0;
        for (all) |v| n += @intFromBool(v.text.len > 0);
        if (n > views.texts) return r.fail(422, "At most {d} views of a board can have words to find.", .{views.texts});
    }

    /// Gives a board a code. One it had before is still its own.
    fn claim(t: *Tx, id: Id, code: []const u8) E!void {
        const has = try store.claimCode(t.c, t.r, t.actor.owner, id, code);
        if (eql(u8, has, id)) return;
        const b = (store.board(t.c, t.r, t.actor.person, has) catch |e| {
            // Its name is none of their business.
            return if (e == error.Known and t.r.status == 404) t.r.fail(409, "The code {s} is taken. Choose another one.", .{code}) else e;
        }).board;
        const name = try rules.short(t.r.a, b.name);
        if (eql(u8, b.code, code)) return t.r.fail(409, "The board “{s}” has the code {s}. Choose another one.", .{ name, code });
        return t.r.fail(409, "{s} was the code of the board “{s}”, and still leads there. Choose another one.", .{ code, name });
    }

    pub fn see(t: *Tx, id: []const u8, seen: m.Seen) E!void {
        var w = t.begin("activity.seen");
        const b = try findBoard(t.c, t.r, t.actor, id);
        // Two devices can have seen the same.
        if (try store.seeEvents(t.c, t.r, t.actor.person, b.board.id, seen) == 0) return;
        w.board = b.board.id;
        w.role = b.role;
        w.to = &.{t.actor.person};
        w.seen = seen;
        try w.save();
    }

    /// Puts a board somewhere else among those of the actor. Everyone has their own order, so this needs no
    /// more than seeing the board, and nobody else is told.
    pub fn moveBoard(t: *Tx, id: []const u8, to: m.Placement) E!void {
        const r = t.r;
        const person = t.actor.person;
        try checkPlace(r, to);
        const b = (try findBoard(t.c, r, t.actor, id)).board;
        if (b.archivedAt != null) return r.fail(409, "This board is archived. Restore it first.", .{});
        const after = if (to.after) |after| try rules.clean(r.a, after) else null;
        if (after) |x| if (eql(u8, x, b.id)) return;
        var all: std.ArrayList(m.BoardSummary) = .fromOwnedSlice(try store.boards(t.c, r, person, false));
        const was = boardWithId(all.items, b.id) orelse return r.internal("board {s} isn't among theirs", .{b.id});
        const moved = all.orderedRemove(was);
        const i = if (after) |x|
            1 + (boardWithId(all.items, x) orelse return r.fail(422, "The board to place it after isn’t one of yours.", .{}))
        else if (to.first) 0 else all.items.len;
        if (i == was) return;
        try all.insert(r.a, i, moved);
        var w = t.begin("boards.sorted");
        w.to = &.{person};
        for (all.items, 1..) |x, n| {
            const at: i64 = @intCast(n);
            if (x.place == at) continue;
            try store.placeBoard(t.c, r, x.id, person, at);
            try w.set("place", x.id, .{ .place = at });
        }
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
        if (p.showLast) |last| {
            if (last < 0 or last > rules.max_card_limit) return t.r.fail(422, "The number of cards or days to show must be between 0 and {d}. 0 shows all cards.", .{rules.max_card_limit});
            l.showLast = last;
        }
        if (p.showDays) |days| l.showDays = days;
        if (p.done) |done| l.done = done;
        if (p.collapsed) |collapsed| l.collapsed = collapsed;
    }

    pub fn createList(t: *Tx, board: []const u8, n: m.NewList) E!m.List {
        const r = t.r;
        const id = try r.orNew(n.id);
        var w = t.begin("list.created");
        const b = try w.activeBoard(board);
        var l: m.List = .{ .id = id, .boardId = b.id, .name = "", .color = "", .cardLimit = 0, .collapsed = false, .position = "" };
        try t.apply(&l, .{ .name = n.name, .color = n.color, .cardLimit = n.cardLimit, .showLast = n.showLast, .showDays = n.showDays, .done = n.done });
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
        if (l.showLast != was.showLast or l.showDays != was.showDays) try w.tell("changed which cards the list {s} shows", .{name});
        if (l.done and !was.done) try w.tell("marked the cards in the list {s} as done", .{name});
        if (was.done and !l.done) try w.tell("stopped counting the cards in the list {s} as done", .{name});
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
        var l = try store.list(t.c, r, t.actor.person, id);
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
        const l = try store.list(t.c, t.r, t.actor.person, id);
        _ = try w.enter(l.boardId);
        if (l.archivedAt == null) return t.r.fail(409, archive_first, .{});
        w.list = l.id;
        try w.gone("list", l.id);
        for (try store.cardsIn(t.c, t.r, l.id)) |x| try w.gone("card", x);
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
        const now = r.now();
        var x: m.Card = .{
            .id = id,
            .code = "",
            .boardId = l.boardId,
            .listId = l.id,
            .title = title,
            .position = try t.cardPosition(l.id, id, .{ .after = n.after, .first = n.first }),
            .hasDescription = n.description.len > 0,
            .createdAt = now,
            .inListSince = now,
        };
        x.assignee = try t.somebody(l.boardId, n.assignee);
        if (x.assignee != null) x.assignedAt = now;
        x.due = try day(r, n.due);
        if (n.labels.len > 0) x.labels = (try t.labeled(l.boardId, null, n.labels, &.{}, &.{})).now;
        x.code = try store.insertCard(t.c, r, x, n.description);
        if (n.id != null) try unused(r, try store.cardLeftovers(t.c, r, id));
        w.unsaid = n.description.len; // the event only tells that there is one
        try w.setCard(x);
        try w.history(x.id, null, "added this card", .{});
        if (x.assignee) |to| try w.history(x.id, null, "{s}", .{try t.assigned(null, to)});
        if (x.due) |due| try w.history(x.id, null, "{s}", .{try dated(r, due)});
        for (try labels.list(r, x.labels)) |label| try w.history(x.id, null, "added the label {s}", .{label});
        try w.save();
        return x;
    }

    /// The day a card is due, or null for none.
    fn day(r: R, given: []const u8) E!?[]const u8 {
        const text = rules.trim(given);
        if (text.len == 0) return null;
        if (!rules.isDay(text)) return r.fail(422, "The due date must be a day, such as 2027-01-15.", .{});
        return text;
    }

    /// Such as "set the due date to January 15", with the year when it is another one.
    fn dated(r: R, due: []const u8) E![]const u8 {
        var b: [27]u8 = undefined;
        const now = r.now().text(&b);
        const month = ([_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" })[(due[5] - '0') * 10 + (due[6] - '0') - 1];
        const other = !eql(u8, now[0..4], due[0..4]);
        return r.print("set the due date to {s} {s}{s}{s}", .{ month, std.mem.trimStart(u8, due[8..], "0"), if (other) ", " else "", if (other) due[0..4] else "" });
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
        if (p.due) |given| {
            const due = try day(r, given);
            if (!eql(u8, due orelse "", x.due orelse "")) {
                x.due = due;
                try store.updateCard(t.c, r, x);
                try w.history(x.id, null, "{s}", .{if (due) |d| try dated(r, d) else "removed the due date"});
            }
        }
        if (p.addLabels.len > 0 or p.removeLabels.len > 0) {
            const to = try t.labeled(x.boardId, x.labels, p.addLabels, p.removeLabels, &.{});
            if (to.did.len > 0) {
                x.labels = to.now;
                try store.updateCard(t.c, r, x);
                for (to.did) |did| try w.history(x.id, null, "{s}", .{did});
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

    /// Changes a card and who has it.
    pub fn changeCard(t: *Tx, id: []const u8, p: m.CardPatch) E!m.Card {
        return (try t.updateCards(&.{.{ .cardId = id, .title = p.title, .description = p.description, .replace = p.replace, .assignee = p.assignee, .due = p.due, .addLabels = p.addLabels, .removeLabels = p.removeLabels }}))[0].card;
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
        const d = try store.previousDescription(t.c, t.r, t.actor.person, entry);
        var x = try w.activeCard(d.cardId);
        try t.describe(&w, &x, d.text, "restored an earlier description");
        if (w.changes.items.len > 0) try w.setCard(x);
        try w.save();
        return x;
    }

    /// Moves a card to another list, or within its own when none is given. Without a board, it stays on its own.
    pub fn moveCard(t: *Tx, id: []const u8, on: []const u8, list: []const u8, place_to: m.Placement) E!m.Card {
        const r = t.r;
        var to = place_to;
        var w = t.begin("card.moved");
        var x = try w.activeCard(id);
        if (on.len > 0) {
            if (list.len == 0) return r.fail(422, "Say which list of that board it goes to.", .{});
            if (!eql(u8, try boardSeen(t.c, r, t.actor, on), x.boardId)) return t.changeBoard(&w, x, on, list, to);
        }
        const into = if (list.len == 0) x.listId else try rules.parseId(r.a, list) orelse (try pickList(r, try store.lists(t.c, r, x.boardId), list)).id;
        const l = try w.activeList(into);
        if (!eql(u8, l.boardId, x.boardId)) return r.fail(422, "That list is on another board. To move the card there, give the board too.", .{});
        if (to.after) |after| {
            to.after = try cardId(t.c, r, t.actor.owner, after);
            if (eql(u8, to.after.?, x.id)) return x;
        }
        x.position = try t.cardPosition(l.id, x.id, to);
        const moved = !eql(u8, x.listId, l.id);
        if (moved) {
            w.from = .{ .id = x.listId, .name = (try store.list(t.c, r, t.actor.person, x.listId)).name };
            x.inListSince = r.now();
        }
        x.listId = l.id;
        try store.updateCard(t.c, r, x);
        try w.setCard(x);
        if (moved) try w.history(x.id, null, "moved this card to {s}", .{l.name});
        try w.save();
        return x;
    }

    /// Moves a card to a list of another board, where it gets a new number. Each board has an event of its own,
    /// and whoever is on only one of them doesn't get to see what the other one is called, except in the
    /// history of the card. left is the one for the board it was on.
    fn changeBoard(t: *Tx, left: *Write, was: m.Card, on: []const u8, list: []const u8, to: m.Placement) E!m.Card {
        const c, const r = .{ t.c, t.r };
        var w = t.begin("card.moved");
        const b = try w.activeBoard(on);
        const l = try pickList(r, try store.lists(c, r, b.id), list);
        const old = (try store.board(c, r, t.actor.person, was.boardId)).board;
        const from: m.ListRef = .{ .id = was.listId, .name = (try store.list(c, r, t.actor.person, was.listId)).name };
        var x = was;
        x.position = try t.cardPosition(l.id, x.id, to);
        x.boardId, x.listId, x.inListSince = .{ b.id, l.id, r.now() };
        if (was.assignee) |a| {
            const stays = for (try store.boardPeople(c, r, b.id)) |p| {
                if (eql(u8, p.id, a.personId orelse "")) break true;
            } else false;
            if (!stays) x.assignee, x.assignedAt = .{ null, null };
        }
        // They are written as on the new board, and keep their colors where it has others.
        const kept = try labels.list(r, was.labels);
        if (kept.len > 0) x.labels = (try t.labeled(b.id, null, kept, &.{}, try labels.colors(r, old.labels))).now;
        x.code = try store.changeBoard(c, r, x.id, b.id);
        try store.updateCard(c, r, x);
        w.from = from;
        try w.setCard(x);
        try w.history(x.id, null, "moved this card from {s} to {s}", .{ old.name, b.name });
        if (was.assignee != null and x.assignee == null) try w.history(x.id, null, "{s}", .{try t.assigned(was.assignee, null)});
        // This comes first, so whoever is on both boards knows where the card is when it leaves the other one.
        try w.save();
        left.leaves = true;
        left.from = from;
        left.list = "";
        try left.gone("card", x.id);
        try left.tell("moved this card to another board", .{});
        try left.save();
        return x;
    }

    // A card has one assignee or none: somebody on its board, or an agent or script.

    /// Gives a card to somebody: a person on its board, or an agent or script of the actor's person, by ID
    /// or name. "me" is the actor, and an empty text is nobody.
    fn assign(t: *Tx, id: []const u8, name: []const u8) E!m.Card {
        var w = t.begin("card.assigned");
        var x = try w.activeCard(id);
        const was = x.assignee;
        x.assignee = try t.somebody(x.boardId, name);
        if (was == null and x.assignee == null) return x;
        if (was != null and x.assignee != null and was.?.same(x.assignee.?)) return x;
        x.assignedAt = if (x.assignee != null) t.r.now() else null;
        w.assignee = x.assignee;
        try store.updateCard(t.c, t.r, x);
        try w.setCard(x);
        try w.history(x.id, null, "{s}", .{try t.assigned(was, x.assignee)});
        try w.save();
        return x;
    }

    /// Finds who can have a card on a board, and never guesses.
    fn somebody(t: *Tx, board_id: Id, given: []const u8) E!?m.ActorRef {
        const r = t.r;
        const name = try rules.joined(r.a, given);
        if (name.len == 0) return null;
        const small = try rules.lower(r.a, name);
        if (eql(u8, small, "me")) return t.actor.ref();
        var all: std.ArrayList(m.ActorRef) = .empty;
        for (try store.boardPeople(t.c, r, board_id)) |p| try all.append(r.a, .of(p));
        const whose = try store.thePerson(t.c, r, t.actor.person);
        for (try store.agents(t.c, r, t.actor.person)) |g| try all.append(r.a, .ofAgent(g, whose.ref));
        const id = try rules.parseId(r.a, name) orelse "";
        var names: std.ArrayList(u8) = .empty;
        var ids: std.ArrayList(u8) = .empty;
        var found: ?m.ActorRef = null;
        var n: usize = 0;
        for (all.items, 0..) |a, i| {
            if (eql(u8, a.key(), id)) return a;
            try names.print(r.a, "{s}{s}", .{ if (i > 0) ", " else "", a.name });
            if (!eql(u8, small, try rules.lower(r.a, a.name))) continue;
            try ids.print(r.a, "{s}{s}", .{ if (n > 0) ", " else "", a.key() });
            found = a;
            n += 1;
        }
        if (n == 1) return found;
        const s = try rules.short(r.a, name);
        if (n == 0) return r.fail(404, "There is nobody called “{s}” to assign this to. It can be: {s}.", .{ s, names.items });
        return r.fail(409, "More than one is called “{s}”. Use the ID of the one you mean: {s}.", .{ s, ids.items });
    }

    /// Says what happened, in words that read after the actor's name.
    fn assigned(t: *Tx, was: ?m.ActorRef, now: ?m.ActorRef) E![]const u8 {
        const a, const me = .{ t.r.a, t.actor.ref() };
        if (now) |to| return if (to.same(me)) "took this card" else t.r.print("assigned this card to {s}", .{try to.to(a, t.actor.person)});
        return if (was.?.same(me)) "left this card" else t.r.print("removed {s} from this card", .{try was.?.to(a, t.actor.person)});
    }

    /// Leaves the cards of an agent or script that is being disconnected with nobody.
    pub fn takeBack(t: *Tx, id: Id) E!void {
        const whose = try store.thePerson(t.c, t.r, t.actor.person);
        const agent = for (try store.agents(t.c, t.r, t.actor.person)) |g| {
            if (eql(u8, g.id, id)) break g;
        } else return;
        for (try store.boardsOf(t.c, t.r, t.actor.person)) |b| {
            var w = t.begin("card.assigned");
            w.board = b.board;
            w.role = .read;
            w.always = true;
            try w.takeBack(t.actor.person, .ofAgent(agent, whose.ref));
            if (w.changes.items.len == 0) continue;
            try w.tell("removed {s} from its cards", .{agent.name});
            try w.save();
        }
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
        var x = try findCard(t.c, r, t.actor, id);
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
        x.inListSince = r.now();
        try w.setCard(x);
        try store.updateCard(t.c, r, x);
        try w.history(x.id, null, "restored this card", .{});
        try w.save();
    }

    pub fn deleteCard(t: *Tx, id: []const u8) E!void {
        var w = t.begin("card.deleted");
        const x = try findCard(t.c, t.r, t.actor, id);
        _ = try w.enter(x.boardId);
        if (x.archivedAt == null) return t.r.fail(409, archive_first, .{});
        w.about(x);
        try w.gone("card", x.id);
        try w.tell("deleted this card", .{});
        try store.deleteCard(t.c, t.r, x.id);
        try w.save();
    }

    const Changed = struct { id: Id, comments: std.ArrayList(m.Comment) = .empty };

    fn changeOne(t: *Tx, change: m.CardChange, all: *std.ArrayList(Changed)) E!void {
        var id: ?Id = null;
        if (change.title != null or change.description != null or change.replace.len > 0 or change.due != null or change.addLabels.len > 0 or change.removeLabels.len > 0) {
            id = (try t.updateCard(change.cardId, .{ .title = change.title, .description = change.description, .replace = change.replace, .due = change.due, .addLabels = change.addLabels, .removeLabels = change.removeLabels })).id;
        }
        if (change.boardId.len > 0 or change.listId.len > 0 or change.after != null or change.first) {
            id = (try t.moveCard(change.cardId, change.boardId, change.listId, .{ .after = change.after, .first = change.first })).id;
        }
        if (change.assignee) |to| id = (try t.assign(change.cardId, to)).id;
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
            const card = try store.card(t.c, r, t.actor.person, x.id);
            const list = try store.list(t.c, r, t.actor.person, card.listId);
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
        var k = try store.checklist(t.c, r, t.actor.person, id);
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
        const k = try store.checklist(t.c, r, t.actor.person, id);
        const x = try w.activeCard(k.cardId);
        const items = try store.items(t.c, r, x.id);
        try store.deleteChecklist(t.c, r, k.id);
        try w.gone("checklist", k.id);
        for (items) |i| if (eql(u8, i.checklistId, k.id)) try w.gone("item", i.id);
        try w.recount(x);
        try w.history(x.id, null, "removed the checklist {s}", .{try rules.short(r.a, k.name)});
        try w.save();
    }

    pub fn createItem(t: *Tx, checklist: Id, n: m.NewText) E!m.Item {
        const r = t.r;
        const id = try r.orNew(n.id);
        const text = try r.line("The item", n.text, rules.max_item);
        var w = t.begin("item.created");
        const k = try store.checklist(t.c, r, t.actor.person, checklist);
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
        var i = try store.item(t.c, r, t.actor.person, id);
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
        const i = try store.item(t.c, r, t.actor.person, id);
        const x = try w.activeCard(i.cardId);
        try store.deleteItem(t.c, r, i.id);
        try w.gone("item", i.id);
        try w.recount(x);
        try w.history(x.id, null, "removed the item “{s}”", .{try rules.short(r.a, i.text)});
        try w.save();
    }

    // Links

    /// Adds a link whose address was checked, and which has a name.
    fn addLink(t: *Tx, card: []const u8, id: Id, address: []const u8, name: []const u8) E!m.Link {
        const r = t.r;
        var w = t.begin("link.created");
        const x = try w.activeCard(card);
        const l: m.Link = .{ .id = id, .cardId = x.id, .url = address, .name = name, .createdAt = r.now() };
        const all = try store.links(t.c, r, x.id);
        for (all) |o| if (eql(u8, o.url, l.url)) return r.fail(409, "That link is already on this card.", .{});
        if (all.len >= rules.max_links) return r.fail(422, "A card can’t have more than {d} links.", .{rules.max_links});
        try store.insertLink(t.c, r, l);
        try w.set("link", l.id, l);
        try w.history(x.id, null, "added the link “{s}”", .{try rules.short(r.a, l.name)});
        try w.save();
        return l;
    }

    pub fn deleteLink(t: *Tx, id: Id) E!void {
        const r = t.r;
        var w = t.begin("link.deleted");
        const l = try store.link(t.c, r, t.actor.person, id);
        const x = try w.activeCard(l.cardId);
        try store.deleteLink(t.c, r, l.id);
        try w.gone("link", l.id);
        try w.history(x.id, null, "removed the link “{s}”", .{try rules.short(r.a, l.name)});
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
        w.excerpt = try rules.excerpt(r.a, said.text, rules.max_excerpt);
        try w.set("comment", said.id, said);
        try w.setCard(x);
        try store.updateCard(t.c, r, x);
        try w.history(x.id, null, "commented", .{});
        try w.save();
        return said;
    }

    /// Names somebody else, or an agent or script. What people do with their own things doesn't need it.
    fn by(t: *Tx, a: m.ActorRef) E![]const u8 {
        if (!a.automated and a.is(t.actor.person)) return "";
        return t.r.print(" by {s}", .{try a.to(t.r.a, t.actor.person)});
    }

    pub fn updateComment(t: *Tx, id: Id, n: m.Text) E!m.Comment {
        const r = t.r;
        const text = try r.comment(n.text);
        var w = t.begin("comment.updated");
        var said = try store.comment(t.c, r, t.actor.person, id);
        _ = try w.activeCard(said.cardId);
        if (!said.author.is(t.actor.person)) return r.fail(403, "Only {s} can edit this comment.", .{said.author.@"for" orelse said.author.name});
        if (eql(u8, said.text, text)) return said;
        said.text = text;
        said.editedAt = r.now();
        w.comment = said.id;
        w.excerpt = try rules.excerpt(r.a, said.text, rules.max_excerpt);
        try w.set("comment", said.id, said);
        try store.updateComment(t.c, r, said);
        try w.history(said.cardId, null, "edited a comment{s}", .{try t.by(said.author)});
        try w.save();
        return said;
    }

    pub fn deleteComment(t: *Tx, id: Id) E!void {
        const r = t.r;
        var w = t.begin("comment.deleted");
        const said = try store.comment(t.c, r, t.actor.person, id);
        var x = try w.activeCard(said.cardId);
        if (!said.author.is(t.actor.person) and w.role.? != .admin) return r.fail(403, "Only {s} or an admin of this board can delete this comment.", .{said.author.@"for" orelse said.author.name});
        try store.deleteComment(t.c, r, said.id);
        x.comments -= 1;
        w.comment = said.id;
        try w.gone("comment", said.id);
        try w.setCard(x);
        try store.updateCard(t.c, r, x);
        try w.history(x.id, null, "deleted a comment{s}", .{try t.by(said.author)});
        try w.save();
    }

    // Everyone on a board can see all of it. What else they may do there goes by their role. Somebody's
    // agents and scripts may do what that person may, except sharing.

    /// Shares a board with somebody, or changes what they may do there.
    pub fn share(t: *Tx, board: []const u8, person: Id, role: m.Role) E!m.Member {
        const c, const r = .{ t.c, t.r };
        try t.onlyPeople();
        if (t.b.most_people > 0) try store.lockTeam(c, r, t.actor.owner);
        var w = t.manage("board.shared");
        const b = try w.activeBoard(board);
        const id = try rules.clean(r.a, person);
        const people = try store.boardPeople(c, r, b.id);
        if (memberOf(people, id)) |x| {
            if (x.role == role) return x;
            if (role != .admin and lastAdmin(people, x)) return t.needsAdmin();
            try w.tell("changed what {s} can do here", .{x.name});
        } else {
            const name = (try store.personOf(c, r, t.actor.owner, id)).ref.name;
            if (t.b.most_people > 0 and people.len >= t.b.most_people) return r.fail(409, "At most {d} people can be on a board.", .{t.b.most_people});
            try w.tell("shared this board with {s}", .{name});
        }
        try store.setBoardPerson(c, r, b.id, id, role);
        const x = memberOf(try store.boardPeople(c, r, b.id), id).?;
        try w.set("member", x.id, x);
        try w.save();
        return x;
    }

    /// Ends somebody's access to a board. Everyone can take themselves off.
    pub fn unshare(t: *Tx, board: []const u8, person: Id) E!void {
        const c, const r = .{ t.c, t.r };
        try t.onlyPeople();
        const id = try rules.clean(r.a, person);
        const myself = eql(u8, id, t.actor.person);
        var w = t.manage("board.shared");
        if (myself) w.needs = .read;
        const b = try w.activeBoard(board);
        const people = try store.boardPeople(c, r, b.id);
        const x = memberOf(people, id) orelse return r.fail(404, "That person isn’t on this board.", .{});
        if (lastAdmin(people, x)) return t.needsAdmin();
        try w.gone("member", id);
        try w.takeBack(id, .of(x));
        if (myself) try w.tell("left this board", .{}) else try w.tell("removed {s} from this board", .{x.name});
        try store.removeBoardPerson(c, r, b.id, id);
        try w.save();
        // The event before this one isn't for them any more.
        var other = t.begin("board.removed");
        other.board = b.id;
        other.role = .admin;
        other.to = &.{id};
        try other.gone("board", b.id);
        try other.save();
    }

    /// Takes somebody who is being removed from the install off all boards. The owner of the install
    /// gets the ones that would be without an admin.
    pub fn leaveAll(t: *Tx, p: m.PersonRef) E!void {
        const c, const r = .{ t.c, t.r };
        const did = try r.print("removed {s} from this board", .{p.name});
        for (try store.boardsOf(c, r, p.id)) |b| try t.takeOff(b.board, p, if (b.alone) t.actor.owner else null, did);
    }

    /// Takes somebody off a board, archived or not. next is who becomes an admin of it instead, if anybody.
    fn takeOff(t: *Tx, board: Id, p: m.PersonRef, next: ?Id, did: []const u8) E!void {
        const c, const r = .{ t.c, t.r };
        var w = t.begin("board.shared");
        w.board = board;
        w.role = .admin;
        try w.tell("{s}", .{did});
        try w.gone("member", p.id);
        try w.takeBack(p.id, .of(p));
        try store.removeBoardPerson(c, r, board, p.id);
        if (next) |id| {
            try store.setBoardPerson(c, r, board, id, .admin);
            try w.set("member", id, memberOf(try store.boardPeople(c, r, board), id).?);
        }
        try w.save();
    }

    /// What becomes of each board of a person who deletes their account, archived ones too.
    pub fn fates(t: *Tx, person: Id) E![]Fate {
        return allFates(t.c, t.r, person);
    }

    /// For somebody who deletes their account. It deletes the boards that nobody else is on, takes them off the
    /// others, and gives those an admin. What they did there stays, under the name that the actor has.
    pub fn depart(t: *Tx, admins: *const std.json.ObjectMap) E!void {
        const c, const r, const a = .{ t.c, t.r, t.actor };
        const me: m.PersonRef = .{ .id = a.person, .name = a.name, .color = a.color orelse "", .picture = a.picture };
        for (try t.fates(a.person)) |f| {
            if (f.deleted) {
                try store.deleteBoard(c, r, f.board.id);
                continue;
            }
            var next: ?Id = if (f.next.len > 0) f.next[0].id else null;
            if (next != null) if (admins.get(f.board.id)) |chosen| {
                next = (memberOf(f.next, try rules.clean(r.a, chosen.string)) orelse
                    return r.fail(409, "Somebody else has to become an admin of {s}, because the one you chose isn’t on it any more. Close this and open it again.", .{f.board.name})).id;
            };
            try t.takeOff(f.board.id, me, next, "left this board");
        }
    }

    /// Replaces the name of the actor in all that they did, and where the history names them. What people wrote
    /// themselves stays as it is.
    pub fn rename(t: *Tx, name: []const u8) E!void {
        const r, const was = .{ t.r, t.actor.person_name };
        var lines: std.ArrayList(m.Line) = .empty;
        // Every line that names somebody who didn't do it: see assigned and ActorRef.to. An agent or script is
        // there as "Codex for Linda".
        for ([_][2][]const u8{
            .{ "assigned this card to ", "" },  .{ "removed ", " from this card" },   .{ "edited a comment by ", "" },     .{ "deleted a comment by ", "" },
            .{ "shared this board with ", "" }, .{ "changed what ", " can do here" }, .{ "removed ", " from this board" },
        }) |l| {
            const whole = try r.print("{s}{s}{s}", .{ l[0], was, l[1] });
            try lines.append(r.a, .{ .head = whole, .tail = whole, .now = try r.print("{s}{s}{s}", .{ l[0], name, l[1] }) });
            try lines.append(r.a, .{ .head = l[0], .tail = try r.print(" for {s}{s}", .{ was, l[1] }), .now = try r.print(" for {s}{s}", .{ name, l[1] }) });
        }
        return store.renameEverywhere(t.c, r, t.actor.owner, t.actor.person, name, lines.items);
    }

    fn needsAdmin(t: *Tx) E {
        return t.r.fail(409, "A board needs an admin. Make somebody else one first.", .{});
    }

    fn onlyPeople(t: *Tx) E!void {
        if (t.actor.automated()) return t.r.fail(403, "Only a person can change who is on a board.", .{});
    }
};

/// What becomes of a board when somebody on it deletes their account.
pub const Fate = struct {
    board: m.Board,
    /// For a board that nobody else is on. Somebody who hasn't come in yet doesn't count.
    deleted: bool = false,
    /// Those who can become its admin, because there would be none. The first one does, unless the person
    /// chooses another. It is empty when nothing changes.
    next: []const m.Member = &.{},
};

pub fn allFates(c: C, r: R, person: Id) E![]Fate {
    const all = try store.boardsOf(c, r, person);
    const out = try r.a.alloc(Fate, all.len);
    for (all, out) |b, *f| {
        f.* = .{ .board = (try store.board(c, r, person, b.board)).board };
        if (!b.alone) continue;
        var next: std.ArrayList(m.Member) = .empty;
        for (try store.boardPeople(c, r, b.board)) |p| if (!eql(u8, p.id, person) and p.invited == null) try next.append(r.a, p);
        // Who can do the most there already comes first, and then who has been there longest.
        std.mem.sort(m.Member, next.items, {}, struct {
            fn before(_: void, x: m.Member, y: m.Member) bool {
                return x.role != y.role and x.role.includes(y.role);
            }
        }.before);
        f.deleted, f.next = .{ next.items.len == 0, next.items };
    }
    std.mem.sort(Fate, out, {}, struct {
        fn before(_: void, x: Fate, y: Fate) bool {
            const by_name = std.mem.order(u8, x.board.name, y.board.name);
            return by_name == .lt or by_name == .eq and std.mem.lessThan(u8, x.board.id, y.board.id);
        }
    }.before);
    return out;
}

/// A board with what is archived on it too. Its cards are only named, because all of them together can be too
/// much to hold in memory.
pub const Whole = struct { board: m.Board, people: []const m.Member, lists: []const struct { list: m.List, cards: []const Id } };

/// A card with all of its history, the oldest first. An entry has the description from before the change, when
/// that is still kept.
pub const WholeCard = struct {
    card: m.Card,
    description: []const u8,
    checklists: []const m.Checklist,
    items: []const m.Item,
    links: []const m.Link,
    comments: []const m.Comment,
    attachments: []const m.Attachment,
    history: []const struct { entry: m.HistoryEntry, previous: []const u8 },
};

fn memberOf(people: []const m.Member, id: Id) ?m.Member {
    return for (people) |p| {
        if (eql(u8, p.id, id)) break p;
    } else null;
}

/// Whether nobody could manage the board without this person. Somebody who hasn't come in yet doesn't
/// count.
fn lastAdmin(people: []const m.Member, x: m.Member) bool {
    if (x.role != .admin) return false;
    return for (people) |p| {
        if (!eql(u8, p.id, x.id) and p.role == .admin and p.invited == null) break false;
    } else true;
}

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
pub const Part = struct {
    lists: []const []const u8 = &.{},
    descriptions: bool = false,
    comments: bool = false,
    /// Without the older cards of lists that show only their last ones. Lists that were asked for have all.
    recent: bool = false,
    /// Only the cards of this view, also older ones.
    view: []const u8 = "",
    /// The day it is for whoever asks. Without it, the day in UTC.
    today: []const u8 = "",
};

/// The ID that cards assigned to the actor have.
fn whoIs(a: Actor) Id {
    return a.agent orelse a.person;
}

/// How much text can be read from the cards of a board at once, in bytes.
const max_text = 5 << 20;

/// The boards of whoever asks, with how many cards each view has.
fn summaries(c: C, r: R, a: Actor, finder: search.Backend, given: []const u8) E![]m.BoardSummary {
    const all = try store.boards(c, r, a.person, a.read_only);
    for (all) |b| {
        if (b.views.len > 0) break;
    } else return all;
    const today = if (given.len > 0) given else try views.date(r, r.now());
    const cards = try store.alike(c, r, a.person);
    const on = try r.a.alloc([]const []const u8, cards.len);
    for (cards, on) |x, *l| l.* = try labels.list(r, x.labels);
    for (all) |*b| {
        const counted = try r.a.dupe(m.View, b.views);
        for (counted) |*v| {
            var f: views.Filter = try .of(r, v.*, whoIs(a), today, b.dueSoon);
            var each: std.ArrayList(i64) = .empty;
            if (v.text.len > 0) {
                // Which cards these are, and not only how many are the same.
                f.found = try finder.having(c, r, a.person, b.id, v.text);
                const lists = try store.lists(c, r, b.id);
                try each.appendNTimes(r.a, 0, lists.len);
                for (try store.cards(c, r, b.id)) |x| {
                    const i = withId(lists, x.listId).?;
                    if (try passes(r, f, x, lists[i].done)) each.items[i] += 1;
                }
                v.cardsPerList = each.items;
                continue;
            }
            var list: Id = "";
            for (cards, on) |x, l| if (eql(u8, x.board, b.id)) {
                if (!eql(u8, x.list, list)) try each.append(r.a, 0);
                list = x.list;
                if (f.fits(l, x.assignee, x.due, x.done)) each.items[each.items.len - 1] += x.cards;
            };
            v.cardsPerList = each.items;
        }
        b.views = counted;
    }
    return all;
}

/// Whether a view shows a card.
fn passes(r: R, f: views.Filter, x: m.Card, done: bool) E!bool {
    if (f.view.text.len > 0 and !f.found.contains(x.id)) return false;
    return f.fits(try labels.list(r, x.labels), if (x.assignee) |to| to.key() else null, x.due, done);
}

fn readBoard(c: C, r: R, a: Actor, finder: search.Backend, id: []const u8, p: Part) E!m.BoardView {
    const seen = try findBoard(c, r, a, id);
    const b = seen.board;
    var v: m.BoardView = .{ .seq = try store.lastSeq(c, r, a.owner), .board = b, .role = seen.role, .people = try store.boardPeople(c, r, b.id), .lists = try store.lists(c, r, b.id), .cards = &.{} };
    if (p.recent and p.lists.len == 0 and p.view.len == 0) try readRecent(c, r, &v) else v.cards = try store.cards(c, r, b.id);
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
    if (p.view.len > 0) {
        const all = try views.list(r, b.views);
        var f: views.Filter = try .of(r, all[try views.find(r, all, p.view)], whoIs(a), if (p.today.len > 0) p.today else try views.date(r, r.now()), b.dueSoon);
        var cards: std.ArrayList(m.Card) = .empty;
        if (f.view.text.len > 0) f.found = try finder.having(c, r, a.person, b.id, f.view.text);
        for (v.cards) |x| if (try passes(r, f, x, v.lists[withId(v.lists, x.listId).?].done)) try cards.append(r.a, x);
        v.cards = cards.items;
    }
    var size: i64 = 0;
    for (v.lists) |l| {
        if (p.descriptions) size += try store.textSize(c, r, l.id, .descriptions);
        if (p.comments) size += try store.textSize(c, r, l.id, .comments);
    }
    if (size > max_text) return r.fail(413, "These cards have {d:.1} MB of text, and {d} MB is the most to read at once. Choose fewer lists, or read the cards one by one.", .{ @as(f64, @floatFromInt(size)) / (1 << 20), max_text >> 20 });
    var descriptions: std.ArrayList(m.Description) = .empty;
    var comments: std.ArrayList(m.Comment) = .empty;
    for (v.lists) |l| {
        if (p.descriptions) try descriptions.appendSlice(r.a, try store.descriptions(c, r, l.id));
        if (p.comments) try comments.appendSlice(r.a, try store.listComments(c, r, l.id));
    }
    if (v.older != null or p.view.len > 0) {
        try onlyOn(r, m.Description, &descriptions, v.cards);
        try onlyOn(r, m.Comment, &comments, v.cards);
    }
    if (descriptions.items.len > 0) v.descriptions = descriptions.items;
    if (comments.items.len > 0) v.comments = comments.items;
    return v;
}

/// The cards that each list shows, and what it leaves out.
fn readRecent(c: C, r: R, v: *m.BoardView) E!void {
    var cards: std.ArrayList(m.Card) = .empty;
    var older: std.ArrayList(m.Older) = .empty;
    const all = std.math.maxInt(i32);
    for (v.lists) |l| {
        if (l.showLast > 0 and !l.showDays) {
            const few, const rest = try latest(c, r, l.id, .{}, l.showLast);
            try cards.appendSlice(r.a, few);
            if (rest) |x| try older.append(r.a, x);
            continue;
        }
        const after: m.Time = if (l.showLast > 0) .{ .us = r.now().us - l.showLast * 86_400_000_000 } else .{ .us = 0 };
        try cards.appendSlice(r.a, try store.latestCards(c, r, l.id, after, .{}, all));
        if (l.showLast > 0) if ((try latest(c, r, l.id, .{ .at = after }, 0))[1]) |x| try older.append(r.a, x);
    }
    std.mem.sort(m.Card, cards.items, {}, struct {
        fn before(_: void, a: m.Card, b: m.Card) bool {
            return switch (std.mem.order(u8, a.position, b.position)) {
                .lt => true,
                .gt => false,
                .eq => std.mem.lessThan(u8, a.id, b.id),
            };
        }
    }.before);
    v.cards = cards.items;
    if (older.items.len > 0) v.older = older.items;
}

/// Some cards of a list, from a place on, and what comes after them.
fn latest(c: C, r: R, in: Id, from: store.Place, few: i64) E!struct { []const m.Card, ?m.Older } {
    const cards = try store.latestCards(c, r, in, .{ .us = 0 }, from, few + 1);
    if (cards.len <= few) return .{ cards, null };
    const next = cards[@intCast(few)];
    var b: [27]u8 = undefined;
    return .{ cards[0..@intCast(few)], .{
        .listId = in,
        .count = try store.countCards(c, r, in, .{ .at = next.inListSince, .id = next.id }),
        .from = try r.print("{s}_{s}", .{ next.inListSince.text(&b), next.id }),
    } };
}

/// Leaves out what is on cards that aren't there.
fn onlyOn(r: R, comptime T: type, all: *std.ArrayList(T), cards: []const m.Card) E!void {
    var there: std.StringHashMapUnmanaged(void) = .empty;
    for (cards) |x| try there.put(r.a, x.id, {});
    var n: usize = 0;
    for (all.items) |x| if (there.contains(x.cardId)) {
        all.items[n] = x;
        n += 1;
    };
    all.shrinkRetainingCapacity(n);
}

fn readCard(c: C, r: R, a: Actor, id: []const u8) E!m.CardView {
    const x = try findCard(c, r, a, id);
    return .{
        .seq = try store.lastSeq(c, r, a.owner),
        .card = x,
        .listName = (try store.list(c, r, a.person, x.listId)).name,
        .description = try store.description(c, r, x.id),
        .checklists = try store.checklists(c, r, x.id),
        .items = try store.items(c, r, x.id),
        .links = try store.links(c, r, x.id),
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

fn Result(comptime f: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(f)).@"fn".return_type.?).error_union.payload;
}

const max_assigned = 500;
/// Enough of a comment for the three lines that show on a phone.
const max_said = 240;

/// Checks where a link leads. Other schemes can run something or fill in a prompt, so only pages work, and
/// the discussions of the ChatGPT app.
fn linkAddress(r: R, given: []const u8) E!url.Url {
    const s = rules.trim(given);
    if (s.len == 0) return r.fail(422, "The link can’t be empty.", .{});
    try r.length("The link", s, rules.max_url);
    const u = url.Url.parse(r.a, s) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else r.fail(422, "That isn’t a full link, such as https://example.com/page.", .{});
    if (eql(u8, u.scheme, "http") or eql(u8, u.scheme, "https")) {
        if (u.at()[0].len > 0) return if (u.user) r.fail(422, "A link can’t have a username or password in it.", .{}) else u;
    } else if (eql(u8, u.scheme, "codex")) {
        if (eql(u8, u.host, "threads") and !u.user and u.query.len == 0 and u.fragment.len == 0 and isDiscussion(u.path)) return u;
    }
    return r.fail(422, "A link has to start with https:// or http://, or be a ChatGPT discussion such as codex://threads/ID.", .{});
}

/// Whether it is the ID of a discussion in the ChatGPT app. With new instead, the app starts one.
fn isDiscussion(path: []const u8) bool {
    if (path.len != 37 or path[0] != '/') return false;
    return for (path[1..], 0..) |c, i| {
        const dash = i == 8 or i == 13 or i == 18 or i == 23;
        if (if (dash) c != '-' else !std.ascii.isHex(c)) break false;
    } else true;
}

pub const Boards = struct {
    db: store.Db,
    hub: live.Hub,
    signs: signs.Signs = undefined,
    /// For everything that a team writes, and for its events.
    text: storage.Limit = undefined,
    events: storage.Passing = undefined,
    /// The most people on one board. 0 is no limit.
    most_people: u32 = 0,
    /// Names links after their pages.
    titles: titles.Titles = undefined,
    /// Looks for cards by their text.
    search: search.Backend = .{ .scan = .{} },

    /// Runs one of the changes above in a transaction, and tells who follows.
    pub fn change(b: *Boards, r: R, actor: Actor, client: []const u8, comptime f: anytype, args: anytype) E!Result(f) {
        b.db.writing.lockUncancelable(r.io);
        defer b.db.writing.unlock(r.io);
        const c = &b.db.writer;
        try c.change(r);
        var t: Tx = .{ .b = b, .c = c, .r = r, .actor = actor, .client = client };
        const value = value: {
            errdefer b.undo(r);
            const value = try @call(.auto, f, .{&t} ++ args);
            if (t.recheck) try store.askToCheck(c, r);
            r.saved = true;
            try c.commit(r);
            break :value value;
        };
        // Still under the lock, so events are told in order.
        // Before the news, which somebody whose access has just ended may not hear.
        if (t.recheck) b.hub.recheck(r.io);
        for (t.said.items) |s| b.hub.tell(r.io, try live.Said.make(b.hub.gpa, s.about, s.payload));
        // After the news, so that it comes before the end of the sign for it.
        for (t.said.items) |s| b.signs.heard(r.io, s.happened);
        if (t.seq > 0) r.seq = t.seq;
        return value;
    }

    /// A change that isn't made by somebody who is known already.
    pub fn write(b: *Boards, r: R, comptime f: anytype, args: anytype) E!Result(f) {
        return b.change(r, .{ .owner = "" }, "", f, args);
    }

    fn undo(b: *Boards, r: R) void {
        // What went wrong before is what to show.
        const status, const message = .{ r.status, r.message };
        b.db.writer.undo(r) catch {};
        r.status, r.message = .{ status, message };
    }

    /// today is the day it is for whoever asks. Without it, it is the day in UTC.
    pub fn boards(b: *Boards, r: R, a: Actor, today: []const u8) E![]m.BoardSummary {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return summaries(c, r, a, b.search, today);
    }

    /// Whether somebody is on any board, also an archived one.
    pub fn any(b: *Boards, r: R, person: Id) E!bool {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return (try store.boardsOf(c, r, person)).len > 0;
    }

    /// The boards that somebody is on, archived ones too.
    pub fn mine(b: *Boards, r: R, person: Id) E![]const Id {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const all = try store.boardsOf(c, r, person);
        const out = try r.a.alloc(Id, all.len);
        for (all, out) |x, *o| o.* = x.board;
        return out;
    }

    pub fn whole(b: *Boards, r: R, a: Actor, id: Id) E!Whole {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const x = (try store.board(c, r, a.person, id)).board;
        const lists = try store.allLists(c, r, id);
        const out = try r.a.alloc(@typeInfo(@FieldType(Whole, "lists")).pointer.child, lists.len);
        for (lists, out) |l, *o| o.* = .{ .list = l, .cards = try store.cardsIn(c, r, l.id) };
        return .{ .board = x, .people = try store.boardPeople(c, r, id), .lists = out };
    }

    pub fn wholeCard(b: *Boards, r: R, a: Actor, id: Id) E!WholeCard {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const v = try readCard(c, r, a, id);
        var all: std.ArrayList(@typeInfo(@FieldType(WholeCard, "history")).pointer.child) = .empty;
        var page = v.history;
        while (page.len > 0) {
            for (page) |h| try all.append(r.a, .{ .entry = h, .previous = if (h.hasPrevious != null) (try store.previousDescription(c, r, a.person, h.id)).text else "" });
            page = if (page.len == store.history_page) try store.history(c, r, v.card.id, page[page.len - 1].id) else &.{};
        }
        std.mem.reverse(@TypeOf(all.items[0]), all.items);
        return .{ .card = v.card, .description = v.description, .checklists = v.checklists, .items = v.items, .links = v.links, .comments = v.comments, .attachments = v.attachments, .history = all.items };
    }

    pub fn board(b: *Boards, r: R, a: Actor, id: []const u8, p: Part) E!m.BoardView {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return readBoard(c, r, a, b.search, id, p);
    }

    /// The cards of a list by when they came into it, one page at a time.
    pub fn latestCards(b: *Boards, r: R, a: Actor, id: Id, from: []const u8) E!m.LatestCards {
        var first: store.Place = .{};
        if (from.len > 0) {
            const wrong = "Use from as it was in the answer before.";
            const at, const card_id = std.mem.cutScalar(u8, from, '_') orelse return r.fail(422, wrong, .{});
            first.at = m.Time.parse(at) orelse return r.fail(422, wrong, .{});
            first.id = try rules.parseId(r.a, card_id) orelse return r.fail(422, wrong, .{});
        }
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const l = try store.list(c, r, a.person, id);
        if (l.archivedAt != null) return r.fail(409, "This list is archived. Restore it first.", .{});
        const seq = try store.lastSeq(c, r, a.owner);
        const cards, const older = try latest(c, r, l.id, first, 100);
        return .{ .seq = seq, .cards = cards, .older = older };
    }

    pub fn card(b: *Boards, r: R, a: Actor, id: []const u8) E!m.CardView {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return readCard(c, r, a, id);
    }

    /// Shows that the actor is busy on a card, for some seconds or, without them, for as long as is usual.
    /// It goes away by itself, and once they did what it is about.
    pub fn working(b: *Boards, r: R, a: Actor, name: []const u8, on: signs.On, seconds: i64) E!void {
        if (seconds < 0 or seconds > signs.most) return r.fail(422, "Say for how long, up to 30 minutes.", .{});
        const usual: i64 = if (a.automated()) signs.usual else switch (on) {
            .thinking, .card => signs.usual,
            .comment => 15,
            .description => 120,
        };
        const x = try b.checkCard(r, a, name);
        if (on == .card) {
            if (!a.automated()) return r.fail(422, "Only agents and scripts can show that they are working on a whole card.", .{});
            const theirs = if (x.assignee) |to| to.same(a.ref()) else false;
            if (!theirs) return r.fail(409, "This card isn’t assigned to you. If it is yours to do, assign it to “me” first. Otherwise show what you do there: thinking, comment, or description.", .{});
        }
        try b.signs.show(r, x, a.ref(), on, if (seconds > 0) seconds else usual);
    }

    /// Ends one thing that the actor shows on a card, or all without it.
    pub fn doneWorking(b: *Boards, r: R, a: Actor, name: []const u8, on: ?signs.On) E!void {
        try a.mayChange(r);
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        b.signs.stop(r.io, (try findCard(c, r, a, name)).id, a.agent orelse a.person, on);
    }

    /// A card, unless it can't be changed.
    pub fn checkCard(b: *Boards, r: R, a: Actor, name: []const u8) E!m.Card {
        try a.mayChange(r);
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        var t: Tx = .{ .b = b, .c = c, .r = r, .actor = a, .client = "" };
        var w = t.begin("");
        return w.activeCard(name);
    }

    pub fn history(b: *Boards, r: R, a: Actor, id: []const u8, before: ?Id) E![]m.HistoryEntry {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.history(c, r, (try findCard(c, r, a, id)).id, before);
    }

    pub fn previousDescription(b: *Boards, r: R, a: Actor, entry: Id) E!m.Description {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.previousDescription(c, r, a.person, entry);
    }

    /// The latest 50 things in the archive, before a time if there is one.
    pub fn archived(b: *Boards, r: R, a: Actor, kind: []const u8, before: ?m.Time) E![]m.Archived {
        if (kind.len > 0 and std.meta.stringToEnum(enum { card, list, board }, kind) == null) return r.fail(422, "The type must be one of: card, list, board.", .{});
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        return store.archived(c, r, a.person, kind, before orelse .{ .us = r.now().us + 3_600_000_000 }, 50);
    }

    /// The newest 500 events of a board, in order.
    /// The labels that cards of a board have, by name.
    pub fn labelsOn(b: *Boards, r: R, a: Actor, id: []const u8) E![]m.LabelInUse {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const on = (try findBoard(c, r, a, id)).board;
        const Use = struct { cards: i64 = 0, values: std.StringArrayHashMapUnmanaged(void) = .empty };
        var uses: std.StringArrayHashMapUnmanaged(Use) = .empty;
        for (try store.labels(c, r, on.id)) |u| if (u.shown > 0) for (try labels.list(r, u.labels)) |x| {
            const l: labels.Label = .of(x);
            const use = try uses.getOrPutValue(r.a, l.name, .{});
            use.value_ptr.cards += u.shown;
            if (l.value) |v| try use.value_ptr.values.put(r.a, v, {});
        };
        const names = try r.a.dupe([]const u8, uses.keys());
        try labels.sort(r, names);
        const colors = try labels.colors(r, on.labels);
        const out = try r.a.alloc(m.LabelInUse, names.len);
        for (names, out) |name, *o| {
            const use = uses.get(name).?;
            const values = try r.a.dupe([]const u8, use.values.keys());
            try labels.sort(r, values);
            o.* = .{ .name = name, .cards = use.cards, .values = values, .color = for (colors) |x| {
                if (eql(u8, x.name, name)) break x.color;
            } else .gray };
        }
        return out;
    }

    pub fn activity(b: *Boards, r: R, a: Actor, id: []const u8, unseen: bool, after: i64, before: i64) E!m.Activity {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const on = (try findBoard(c, r, a, id)).board.id;
        const seq = try store.lastSeq(c, r, a.owner);
        const rows = if (unseen) try store.eventsUnseen(c, r, a.person, on, 500) else try store.eventsTold(c, r, a.owner, on, after, if (before == 0) std.math.maxInt(i64) else before, 500);
        const events = try r.a.alloc(m.Raw, rows.len);
        // Without what changed, which is an empty list then.
        for (rows, 1..) |row, i| events[rows.len - i] = .{ .text = try r.print("{s},\"changes\":[]}}", .{row[0 .. row.len - 1]}) };
        return .{ .seq = seq, .events = events };
    }

    /// What somebody looks for: cards with all the words that fit the filter, on the boards that they see.
    pub const Wanted = struct {
        text: []const u8 = "",
        labels: []const []const u8 = &.{},
        all_labels: bool = false,
        /// Names or IDs, me, and nobody.
        people: []const []const u8 = &.{},
        due: []const m.Due = &.{},
        /// Only on these boards, and on all without any.
        on: []const []const u8 = &.{},
        /// The cards of this board come first.
        first: []const u8 = "",
        archived: bool = false,
        /// The day it is for whoever asks. Without it, the day in UTC.
        today: []const u8 = "",
        /// Also says how many cards there are of each kind.
        counts: bool = false,
    };

    pub fn findCards(b: *Boards, r: R, a: Actor, w: Wanted) E!m.Found {
        const words = if (w.text.len > 0) try search.split(r, w.text) else &.{};
        if (@max(w.labels.len, w.people.len, w.due.len, w.on.len) > views.picks) return r.fail(422, "Use at most {d} labels, people, or boards.", .{views.picks});
        const names = try r.a.alloc([]const u8, w.labels.len);
        for (w.labels, names) |x, *o| o.* = try rules.lower(r.a, try (try labels.read(r, x)).text(r));
        try r.enter(.searches, "You’re searching for too much at the same time. Wait a moment and try again.");
        defer if (r.part) |p| p.give(.searches);
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        var q: search.Query = .{ .person = a.person, .words = words, .archived = w.archived, .counts = w.counts, .filter = .{
            .labels = names,
            .all_labels = w.all_labels,
            .people = try whose(c, r, a, w.people),
            .due = w.due,
            .who = whoIs(a),
            .today = if (w.today.len > 0) w.today else try views.date(r, r.now()),
        } };
        if (w.on.len > 0) {
            const on = try r.a.alloc(Id, w.on.len);
            for (w.on, on) |x, *id| id.* = (try findBoard(c, r, a, x)).board.id;
            q.on = on;
        }
        if (w.first.len > 0) q.first = (try findBoard(c, r, a, w.first)).board.id;
        var out = try b.search.find(c, r, q);
        if (out.counts != null) {
            out.assignees = try store.assignees(c, r, a.person);
            out.labels = try labelsOf(c, r, a.person, q.first);
        }
        return out;
    }

    /// The colors of all names. One that several boards have has that of the first board, or of the one that comes first.
    fn labelsOf(c: C, r: R, person: Id, first: ?Id) E![]const m.LabelColors {
        var all: std.StringArrayHashMapUnmanaged(m.LabelColors) = .empty;
        for (try store.labelsOfAll(c, r, person, first)) |saved| for (try labels.colors(r, saved)) |x| {
            const has = try all.getOrPut(r.a, try rules.lower(r.a, x.name));
            if (!has.found_existing) has.value_ptr.* = x;
        };
        return all.values();
    }

    /// All cards of a board with the words, for an app that has the board and not all of its texts.
    pub fn having(b: *Boards, r: R, a: Actor, id: []const u8, text: []const u8) E!m.Having {
        try r.enter(.searches, "You’re searching for too much at the same time. Wait a moment and try again.");
        defer if (r.part) |p| p.give(.searches);
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        const found = try b.search.having(c, r, a.person, (try findBoard(c, r, a, id)).board.id, text);
        const ids = try r.a.alloc(Id, found.count());
        var it = found.keyIterator();
        for (ids) |*x| x.* = it.next().?.*;
        return .{ .cards = ids };
    }

    /// The IDs of people and agents by name. A name can be that of several, and then all of them are meant.
    fn whose(c: C, r: R, a: Actor, given: []const []const u8) E![]const Id {
        var out: std.ArrayList(Id) = .empty;
        var all: std.ArrayList(m.ActorRef) = .empty;
        for (given) |x| {
            const name = try r.line("The name of a person", x, rules.max_name);
            const small = try rules.lower(r.a, name);
            const id = if (eql(u8, small, views.me)) views.me else if (eql(u8, small, views.nobody)) views.nobody else try rules.parseId(r.a, name);
            if (id) |known| {
                try out.append(r.a, known);
                continue;
            }
            if (all.items.len == 0) {
                for (try store.boards(c, r, a.person, false)) |b| for (b.people) |p| try all.append(r.a, .of(p));
                const me = try store.thePerson(c, r, a.person);
                for (try store.agents(c, r, a.person)) |g| try all.append(r.a, .ofAgent(g, me.ref));
                try all.appendSlice(r.a, try store.assignees(c, r, a.person));
            }
            const was = out.items.len;
            for (all.items) |p| {
                if (eql(u8, small, try rules.lower(r.a, p.name)) and !among(out.items[was..], p.key())) try out.append(r.a, p.key());
            }
            if (out.items.len == was) return r.fail(404, "There is nobody called “{s}” on your boards.", .{try rules.short(r.a, name)});
        }
        return out.items;
    }

    /// Adds a link to a card. Without a name, it gets the title of its page.
    pub fn createLink(b: *Boards, r: R, a: Actor, client: []const u8, card_name: []const u8, n: m.NewLink) E!m.Link {
        const id = try r.orNew(n.id);
        const u = try linkAddress(r, n.url);
        var name = rules.trim(n.name);
        if (name.len == 0) {
            // Before the change starts, because others wait for that.
            name = try b.linkTitle(r, a, card_name, n.url);
            if (name.len == 0) {
                const host = u.at()[0];
                name = std.mem.cutPrefix(u8, host, "www.") orelse host;
            }
            if (eql(u8, u.scheme, "codex")) name = "Discussion in ChatGPT";
        }
        name = try r.line("The name", name, rules.max_name);
        return b.change(r, a, client, Tx.addLink, .{ card_name, id, try u.text(r.a), name });
    }

    /// The title of the page that a link leads to, or nothing when it gives none. It is for whoever can
    /// change the card.
    pub fn linkTitle(b: *Boards, r: R, a: Actor, card_name: []const u8, link: []const u8) E![]const u8 {
        _ = try b.checkCard(r, a, card_name);
        const u = try linkAddress(r, link);
        if (b.titles.gate.which == .off or eql(u8, u.scheme, "codex")) return "";
        try r.enter(.titles, "You’re adding too many links at the same time. Wait a moment and try again.");
        defer if (r.part) |p| p.give(.titles);
        var name = try rules.joined(r.a, b.titles.title(r.a, u) catch |e| return if (e == error.Busy) r.busy() else error.OutOfMemory);
        if (rules.nth(name, rules.max_name) != null) name = try r.print("{s}…", .{rules.trim(name[0..rules.nth(name, rules.max_name - 1).?])});
        return if (rules.savable(name)) name else "";
    }

    /// The cards that somebody has, from all boards they see: the actor, or with person whoever the actor
    /// belongs to. Those in lists for cards that are done are only counted, unless list is one of them.
    pub fn assigned(b: *Boards, r: R, a: Actor, person: bool, list: []const u8) E!m.Assigned {
        const who: m.ActorRef = if (person) .{ .name = "", .automated = false, .personId = a.person } else a.ref();
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        var all: m.Assigned = .{ .seq = try store.lastSeq(c, r, a.owner), .cards = &.{}, .done = &.{} };
        const in: ?Id = if (list.len > 0) (try store.list(c, r, a.person, try rules.clean(r.a, list))).id else null;
        if (in == null) all.done = try store.assignedDone(c, r, a.person, who);
        const cards = try store.assignedTo(c, r, a.person, who, in, max_assigned + 1);
        for (cards) |*x| if (x.lastComment) |*said| {
            if (said.author.same(who)) x.lastComment = null else said.text = try rules.excerpt(r.a, said.text, max_said);
        };
        all.cards = cards[0..@min(cards.len, max_assigned)];
        if (cards.len > max_assigned) all.more = true;
        return all;
    }

    /// What a page shows: the start, a board or a card, by the code in its address.
    pub fn start(b: *Boards, r: R, a: Actor, path: []const u8) E!Start {
        const c = try b.db.read(r);
        defer b.db.done(r, c);
        var s: Start = .{ .seq = try store.lastSeq(c, r, a.owner) };
        if (eql(u8, path, "/")) {
            const all = try summaries(c, r, a, b.search, "");
            if (all.len > 0) s.boards = all;
        } else if (std.mem.cutPrefix(u8, path, "/b/")) |rest| {
            // A view comes after the code of its board. The page finds it by itself.
            const code = rest[0 .. std.mem.findScalar(u8, rest, '/') orelse rest.len];
            const upper = try rules.upper(r.a, code);
            if (rules.isBoardCode(upper)) {
                s.board = try readBoard(c, r, a, b.search, code, .{ .recent = true });
            } else if (rules.cardCode(upper) != null) {
                s.card = try readCard(c, r, a, code);
                s.board = try readBoard(c, r, a, b.search, s.card.?.card.boardId, .{ .recent = true });
            } else return r.fail(404, "There is nothing at this address.", .{});
        }
        return s;
    }
};
