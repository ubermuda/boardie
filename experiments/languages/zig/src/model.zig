//! What the API sends and takes. The names are those in the JSON.
const std = @import("std");

pub const Id = []const u8;

/// Microseconds since 1970, as in the database.
pub const Time = struct {
    us: i64,

    pub fn jsonStringify(t: Time, w: anytype) !void {
        var b: [27]u8 = undefined;
        try w.write(t.text(&b));
    }

    /// As Go writes it: without zeros at the end of the fraction.
    pub fn text(t: Time, b: *[27]u8) []const u8 {
        const secs = @divFloor(t.us, 1_000_000);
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

pub const Board = struct { id: Id, code: []const u8, name: []const u8, color: []const u8, createdAt: Time, archivedAt: ?Time = null };

pub const BoardSummary = struct { id: Id, code: []const u8, name: []const u8, color: []const u8, createdAt: Time, cardsPerList: Raw };

pub const List = struct { id: Id, boardId: Id, name: []const u8, color: []const u8, cardLimit: i64, collapsed: bool, position: []const u8, archivedAt: ?Time = null };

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
    createdAt: Time,
    archivedAt: ?Time = null,
};

pub const Description = struct { cardId: Id, text: []const u8 };
pub const Checklist = struct { id: Id, cardId: Id, name: []const u8, position: []const u8 };
pub const Item = struct { id: Id, checklistId: Id, cardId: Id, text: []const u8, done: bool, position: []const u8 };
pub const ActorRef = struct { name: []const u8, automated: bool, agentId: ?Id = null, color: ?[]const u8 = null, icon: ?[]const u8 = null };
pub const Comment = struct { id: Id, cardId: Id, author: ActorRef, text: []const u8, createdAt: Time, editedAt: ?Time = null };
/// hasPrevious is true or left out.
pub const HistoryEntry = struct { id: Id, cardId: Id, actor: ActorRef, text: []const u8, at: Time, hasPrevious: ?bool = null };
pub const Attachment = struct { id: Id, cardId: Id, name: []const u8, size: i64, type: []const u8, hasPreview: bool, createdAt: Time };

/// The Go server's description in internal/access/model.go says what each is.
pub const Agent = struct { id: Id, name: []const u8, color: []const u8, icon: ?[]const u8, kind: []const u8, keyEnding: ?[]const u8, createdAt: Time, lastActiveAt: ?Time = null, readOnly: bool, paused: bool };

pub const BoardView = struct { seq: i64, board: Board, lists: []const List, cards: []const Card, descriptions: ?[]const Description = null, comments: ?[]const Comment = null };

pub const CardView = struct {
    seq: i64,
    card: Card,
    listName: []const u8,
    description: []const u8,
    checklists: []const Checklist,
    items: []const Item,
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
    createdAt: Time,
    archivedAt: ?Time,
    listName: []const u8,
    boardName: []const u8,
};

pub const Found = struct { cards: []const FoundCard, more: bool };
pub const Activity = struct { seq: i64, events: []const Raw };
pub const ChangedCard = struct { card: Card, listName: []const u8, comments: ?[]const Comment };

// Events

pub const ListRef = struct { id: Id, name: []const u8 };
pub const Seen = struct { after: i64, through: i64 };
pub const Change = struct { kind: []const u8, id: Id, value: ?Raw };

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
    commentId: ?Id,
    excerpt: ?[]const u8,
    client: ?[]const u8,
    seen: ?Seen,
    changes: []const Change,
};

// What requests bring

pub const Placement = struct { after: ?Id = null, first: bool = false };
pub const BoardColor = enum { blue, plum, forest, coral, graphite };
pub const ListColor = enum { none, sky, lime, amber, rose, lilac };
pub const NewBoard = struct { id: ?Id = null, name: []const u8, code: []const u8 = "", color: ?BoardColor = null, lists: ?[]const []const u8 = null, listIds: []const Id = &.{} };
pub const BoardPatch = struct { name: ?[]const u8 = null, code: ?[]const u8 = null, color: ?BoardColor = null };
pub const NewList = struct { id: ?Id = null, after: ?Id = null, first: bool = false, name: []const u8, color: ListColor = .none, cardLimit: i64 = 0 };
pub const ListPatch = struct { name: ?[]const u8 = null, color: ?ListColor = null, cardLimit: ?i64 = null, collapsed: ?bool = null };
pub const NewCard = struct { id: ?Id = null, after: ?Id = null, first: bool = false, title: []const u8, description: []const u8 = "" };
pub const Replacement = struct { old: []const u8, new: []const u8 };
pub const CardPatch = struct { title: ?[]const u8 = null, description: ?[]const u8 = null, replace: []const Replacement = &.{} };
pub const MoveCard = struct { after: ?Id = null, first: bool = false, listId: Id };
pub const CardChange = struct {
    after: ?Id = null,
    first: bool = false,
    cardId: Id,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    replace: []const Replacement = &.{},
    listId: Id = "",
    comment: ?[]const u8 = null,
};
pub const CardChanges = struct { cards: []const CardChange };
pub const NewChecklist = struct { id: ?Id = null, name: []const u8 };
pub const Name = struct { name: []const u8 };
pub const NewText = struct { id: ?Id = null, text: []const u8 };
pub const Text = struct { text: []const u8 };
pub const ItemPatch = struct { text: ?[]const u8 = null, done: ?bool = null };
