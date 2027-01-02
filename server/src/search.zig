//! Finding cards by their text, and by what filters know. What looks for them is a backend, which only says which cards it found.
//! Everybody else asks find below, and never a backend. See ADR-030.
const std = @import("std");
const m = @import("model.zig");
const rules = @import("rules.zig");
const labels = @import("labels.zig");
const store = @import("store.zig");
const views = @import("views.zig");
const R = *rules.Request;
const C = *store.Connection;
const E = rules.Request.Error;
const Id = m.Id;

/// The most that one answer has.
pub const most = 25;

pub const Query = struct {
    person: Id,
    /// In small letters. Without any, all cards have them.
    words: []const []const u8 = &.{},
    /// Only these boards.
    on: ?[]const Id = null,
    /// The cards of this board come first.
    first: ?Id = null,
    /// Only what is in the archive, and otherwise only the rest.
    archived: bool = false,
    filter: Filter,
    /// Also says how many cards with the words are the same to a filter, whatever this one asks for.
    counts: bool = false,
    limit: usize = most + 1,
    /// Whether each card comes with the text that says why it was found.
    reasons: bool = true,

    fn asks(q: Query) bool {
        return q.words.len > 0 or q.on != null or q.filter.asks();
    }
};

/// The words of a text, in small letters.
pub fn split(r: R, text: []const u8) E![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, try rules.lower(r.a, try r.line("The text to find", text, rules.max_name)), ' ');
    while (it.next()) |x| try words.append(r.a, x);
    return if (words.items.len > 10) r.fail(422, "Use at most 10 words.", .{}) else words.items;
}

/// What a card must have besides the words, as in views.zig. Here capitals make no difference, because two
/// boards can write a label in different ways.
pub const Filter = struct {
    /// In small letters.
    labels: []const []const u8 = &.{},
    all_labels: bool = false,
    people: []const Id = &.{},
    due: []const m.Due = &.{},
    who: Id,
    today: []const u8,

    fn asks(f: Filter) bool {
        return f.labels.len + f.people.len + f.due.len > 0;
    }

    /// On a board that calls a card due soon this many days ahead.
    fn on(f: Filter, r: R, days: i64) E!views.Filter {
        return .of(r, .{ .id = "", .name = "", .slug = "", .labels = f.labels, .allLabels = f.all_labels, .people = f.people, .due = f.due }, f.who, f.today, days);
    }
};

/// A card, and the text that says why it was found. Left out when its title does.
pub const Match = struct { id: Id, found: ?m.FoundText = null };

/// The best cards first, at most as many as were asked for, and how many cards there are of each kind.
pub const Looked = struct { matches: []const Match, counts: []const m.AlikeCards = &.{} };

/// What a backend can do besides finding cards. The answer leaves out what it can't, and apps only offer
/// what an answer has.
pub const Features = struct {
    /// It can look in the archive.
    archive: bool,
    /// It can filter, and count. Nobody checks its numbers, so they have to be right about who sees what.
    filters: bool,
};

/// To add one, write a struct with these functions and name it here.
pub const Backend = union(enum) {
    scan: Scan,

    pub fn features(b: Backend) Features {
        return switch (b) {
            inline else => |x| x.features(),
        };
    }

    /// It may be wrong about who sees what, or know cards that are gone.
    fn look(b: Backend, c: C, r: R, q: Query) E!Looked {
        return switch (b) {
            inline else => |x| x.look(c, r, q),
        };
    }

    /// The IDs of all cards on a board with the words of any of some texts, without those in the archive. Whoever
    /// asks knows which cards the person sees.
    pub fn having(b: Backend, c: C, r: R, person: Id, board: Id, texts: []const []const u8) E!std.StringHashMapUnmanaged(void) {
        var out: std.StringHashMapUnmanaged(void) = .empty;
        for (texts) |text| {
            const q: Query = .{ .person = person, .words = try split(r, text), .on = &.{board}, .filter = .{ .who = person, .today = "" }, .limit = std.math.maxInt(usize), .reasons = false };
            for ((try b.look(c, r, q)).matches) |x| try out.put(r.a, x.id, {});
        }
        return out;
    }

    fn count(b: Backend, c: C, r: R, q: Query) E!i64 {
        return switch (b) {
            inline else => |x| x.count(c, r, q),
        };
    }

    /// The cards with all the words that fit the filter. Whatever the backend says, only those that the person
    /// sees are in the answer.
    pub fn find(b: Backend, c: C, r: R, q: Query) E!m.Found {
        const can = b.features();
        if (q.archived and !can.archive) return r.fail(422, "Search doesn’t look in the archive here.", .{});
        if (q.filter.asks() and !can.filters) return r.fail(422, "Search finds only words here.", .{});
        var asked = q;
        asked.counts = q.counts and can.filters;
        // Only to know how many there are of each kind.
        if (!q.asks()) asked.limit = 0;
        const looked = try b.look(c, r, asked);
        const all = looked.matches;
        const part = all[0..@min(all.len, most)];
        const ids = try r.a.alloc(Id, part.len);
        for (part, ids) |x, *id| id.* = x.id;
        const known = if (part.len > 0) try store.foundCards(c, r, q.person, try rules.json(r.a, ids), q.archived) else &.{};
        var cards: std.ArrayList(m.FoundCard) = try .initCapacity(r.a, known.len);
        for (part) |x| for (known) |card| if (std.mem.eql(u8, card.id, x.id)) {
            cards.appendAssumeCapacity(card);
            cards.items[cards.items.len - 1].found = x.found;
            break;
        };
        var out: m.Found = .{ .cards = cards.items, .more = all.len > most };
        if (asked.counts) out.counts = looked.counts;
        if (can.archive and !q.archived and q.asks()) {
            var archive = q;
            archive.archived = true;
            const n = try b.count(c, r, archive);
            if (n > 0) out.archived = n;
        }
        return out;
    }
};

/// Reads all texts on the boards that somebody sees, without an index. It finds parts of words, and the
/// database is always right about what there is.
pub const Scan = struct {
    fn features(_: Scan) Features {
        return .{ .archive = true, .filters = true };
    }

    fn look(_: Scan, c: C, r: R, q: Query) E!Looked {
        const words = try rules.json(r.a, q.words);
        var sieve: Sieve = .{ .r = r, .q = q };
        var out: std.ArrayList(Match) = .empty;
        var unclear: std.ArrayList(Id) = .empty;
        for (try store.scanCards(c, r, q, try boards(r, q), words)) |x| {
            if (q.counts) try sieve.add(x);
            if (out.items.len == q.limit or !try sieve.fits(x)) continue;
            try out.append(r.a, .{ .id = x.id });
            if (q.reasons and !x.named) try unclear.append(r.a, x.id);
        }
        if (unclear.items.len > 0) for (try store.scanTexts(c, r, try rules.json(r.a, unclear.items), words)) |t| for (out.items) |*o| {
            if (!std.mem.eql(u8, o.id, t.id)) continue;
            const gone = try missing(r.a, t.title, q.words);
            if (t.description_at > 0) {
                o.found = .{ .in = .description, .text = try around(r, t.description, t.description_at, gone), .author = null };
            } else if (t.item_at > 0) {
                o.found = .{ .in = .item, .text = try around(r, t.item, t.item_at, gone), .author = null };
            } else if (t.comment_at > 0) {
                o.found = .{ .in = .comment, .text = try around(r, t.comment, t.comment_at, gone), .author = t.author };
            }
        };
        return .{ .matches = out.items, .counts = sieve.counts.values() };
    }

    fn count(_: Scan, c: C, r: R, q: Query) E!i64 {
        const words = try rules.json(r.a, q.words);
        if (!q.filter.asks()) return store.scanCount(c, r, q, try boards(r, q), words);
        var sieve: Sieve = .{ .r = r, .q = q };
        var n: i64 = 0;
        for (try store.scanCards(c, r, q, try boards(r, q), words)) |x| {
            if (try sieve.fits(x)) n += 1;
        }
        return n;
    }

    fn boards(r: R, q: Query) E!?[]const u8 {
        return if (q.on) |on| try rules.json(r.a, on) else null;
    }

    /// Asks cards what the filter wants to know. Many have the same labels, and few boards have another idea
    /// of soon.
    const Sieve = struct {
        r: R,
        q: Query,
        labels: std.StringHashMapUnmanaged([]const []const u8) = .empty,
        filters: std.AutoHashMapUnmanaged(i64, views.Filter) = .empty,
        counts: std.StringArrayHashMapUnmanaged(m.AlikeCards) = .empty,

        fn filter(s: *Sieve, days: i64) E!views.Filter {
            const has = try s.filters.getOrPut(s.r.a, days);
            if (!has.found_existing) has.value_ptr.* = try s.q.filter.on(s.r, days);
            return has.value_ptr.*;
        }

        fn fits(s: *Sieve, x: store.Scanned) E!bool {
            if (!s.q.filter.asks()) return true;
            var on: []const []const u8 = &.{};
            if (x.labels) |saved| if (s.q.filter.labels.len > 0) {
                const has = try s.labels.getOrPut(s.r.a, saved.text);
                if (!has.found_existing) has.value_ptr.* = try labels.list(s.r, .{ .text = try rules.lower(s.r.a, saved.text) });
                on = has.value_ptr.*;
            };
            return (try s.filter(x.dueSoon)).fits(on, x.assignee, x.due, x.done);
        }

        fn add(s: *Sieve, x: store.Scanned) E!void {
            const due = (try s.filter(x.dueSoon)).when(x.due, x.done);
            const key = try s.r.print("{s}{s}{s}{s}", .{ x.board, x.assignee orelse "-", if (due) |d| @tagName(d) else "-", if (x.labels) |l| l.text else "" });
            const has = try s.counts.getOrPut(s.r.a, key);
            if (!has.found_existing) has.value_ptr.* = .{ .boardId = x.board, .labels = x.labels, .assignee = x.assignee, .due = due, .cards = 0 };
            has.value_ptr.cards += 1;
        }
    };

    fn missing(a: std.mem.Allocator, title: []const u8, words: []const []const u8) ![]const []const u8 {
        const small = try rules.lower(a, title);
        var out: std.ArrayList([]const u8) = .empty;
        for (words) |w| if (std.mem.find(u8, small, w) == null) try out.append(a, w);
        return out.items;
    }

    /// What comes from the database starts a bit before the word, unless the text does.
    fn around(r: R, text: []const u8, at: i64, words: []const []const u8) ![]const u8 {
        return rules.partWith(r.a, text, words, at > store.TextsOf.before + 1);
    }
};
