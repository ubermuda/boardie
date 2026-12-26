//! The few functions of SQLite that the server needs, and how rows become structs.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const rules = @import("rules.zig");
const Request = rules.Request;

const c = struct {
    extern fn sqlite3_open_v2(path: [*:0]const u8, db: *?*Db, flags: c_int, vfs: ?[*:0]const u8) c_int;
    extern fn sqlite3_exec(db: *Db, sql: [*:0]const u8, row: ?*anyopaque, context: ?*anyopaque, message: ?*anyopaque) c_int;
    extern fn sqlite3_prepare_v3(db: *Db, sql: [*]const u8, len: c_int, flags: c_uint, out: *?*Statement, tail: ?*anyopaque) c_int;
    extern fn sqlite3_step(s: *Statement) c_int;
    extern fn sqlite3_reset(s: *Statement) c_int;
    extern fn sqlite3_changes(db: *Db) c_int;
    extern fn sqlite3_extended_errcode(db: *Db) c_int;
    extern fn sqlite3_errmsg(db: *Db) [*:0]const u8;
    extern fn sqlite3_bind_null(s: *Statement, i: c_int) c_int;
    extern fn sqlite3_bind_int64(s: *Statement, i: c_int, v: i64) c_int;
    extern fn sqlite3_bind_text(s: *Statement, i: c_int, v: [*]const u8, len: c_int, free: ?*const anyopaque) c_int;
    extern fn sqlite3_bind_blob(s: *Statement, i: c_int, v: [*]const u8, len: c_int, free: ?*const anyopaque) c_int;
    extern fn sqlite3_column_type(s: *Statement, i: c_int) c_int;
    extern fn sqlite3_column_int64(s: *Statement, i: c_int) i64;
    extern fn sqlite3_column_text(s: *Statement, i: c_int) ?[*]const u8;
    extern fn sqlite3_column_bytes(s: *Statement, i: c_int) c_int;
    extern fn sqlite3_create_function_v2(db: *Db, name: [*:0]const u8, args: c_int, flags: c_int, context: ?*anyopaque, f: *const fn (*Context, c_int, [*]*Value) callconv(.c) void, step: ?*anyopaque, final: ?*anyopaque, destroy: ?*anyopaque) c_int;
    extern fn sqlite3_value_text(v: *Value) ?[*]const u8;
    extern fn sqlite3_value_bytes(v: *Value) c_int;
    extern fn sqlite3_result_text(x: *Context, v: [*]const u8, len: c_int, free: isize) void;
    extern fn sqlite3_result_error_nomem(x: *Context) void;

    const Db = opaque {};
    const Statement = opaque {};
    const Context = opaque {};
    const Value = opaque {};

    const row = 100;
    const done = 101;
    const null_type = 5;
};

pub const Error = Request.Error;

/// Binary data, such as the hash of a key.
pub const Blob = struct { bytes: []const u8 };

pub const Connection = struct {
    db: *c.Db,
    /// Prepared statements by the address of their SQL, which is part of the program.
    statements: std.AutoHashMapUnmanaged(usize, *c.Statement) = .empty,
    gpa: Allocator,

    pub fn open(gpa: Allocator, path: [:0]const u8, write: bool) error{Closed}!Connection {
        var db: ?*c.Db = null;
        // Reading and writing, creating it, and no locks, as only one thread uses a connection at a time.
        if (c.sqlite3_open_v2(path, &db, 2 | 4 | 0x8000, null) != 0) return error.Closed;
        const settings =
            \\PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;
            \\PRAGMA cache_size=-1000; PRAGMA journal_size_limit=4194304;
        ;
        if (c.sqlite3_exec(db.?, settings, null, null, null) != 0) return error.Closed;
        if (!write and c.sqlite3_exec(db.?, "PRAGMA query_only=ON", null, null, null) != 0) return error.Closed;
        // Text in UTF-8, and the same answer for the same text.
        if (c.sqlite3_create_function_v2(db.?, "fold", 1, 1 | 0x800, null, fold, null, null, null) != 0) return error.Closed;
        return .{ .db = db.?, .gpa = gpa };
    }

    fn failed(self: *Connection, r: *Request) Error {
        return r.internal("{s}", .{c.sqlite3_errmsg(self.db)});
    }

    fn prepare(self: *Connection, r: *Request, comptime sql: []const u8) Error!*c.Statement {
        const slot = try self.statements.getOrPut(self.gpa, @intFromPtr(sql.ptr));
        if (slot.found_existing) return slot.value_ptr.*;
        errdefer _ = self.statements.remove(@intFromPtr(sql.ptr));
        var s: ?*c.Statement = null;
        // Kept for long.
        if (c.sqlite3_prepare_v3(self.db, sql.ptr, sql.len, 1, &s, null) != 0) return self.failed(r);
        slot.value_ptr.* = s.?;
        return s.?;
    }

    /// Text that goes in has to stay until the statement is reset, which it does: it lives as long as the request.
    fn bind(s: *c.Statement, i: c_int, v: anytype) c_int {
        return switch (@TypeOf(v)) {
            i64 => c.sqlite3_bind_int64(s, i, v),
            bool => c.sqlite3_bind_int64(s, i, @intFromBool(v)),
            model.Time => c.sqlite3_bind_int64(s, i, v.us),
            []const u8 => c.sqlite3_bind_text(s, i, v.ptr, @intCast(v.len), null),
            Blob => c.sqlite3_bind_blob(s, i, v.bytes.ptr, @intCast(v.bytes.len), null),
            ?[]const u8, ?model.Time => if (v) |x| bind(s, i, x) else c.sqlite3_bind_null(s, i),
            else => |T| @compileError("can't save " ++ @typeName(T)),
        };
    }

    fn start(self: *Connection, r: *Request, comptime sql: []const u8, args: anytype) Error!*c.Statement {
        const s = try self.prepare(r, sql);
        inline for (args, 1..) |v, i| if (bind(s, i, v) != 0) return self.failed(r);
        return s;
    }

    /// Runs a statement and returns how many rows it changed.
    pub fn run(self: *Connection, r: *Request, comptime sql: []const u8, args: anytype) Error!usize {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        if (c.sqlite3_step(s) != c.done) return self.failed(r);
        return @intCast(c.sqlite3_changes(self.db));
    }

    /// Adds a row about something that may be there already.
    pub fn insert(self: *Connection, r: *Request, comptime what: []const u8, comptime sql: []const u8, args: anytype) Error!void {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        if (c.sqlite3_step(s) == c.done) return;
        return switch (c.sqlite3_extended_errcode(self.db)) {
            1555, 2067 => r.fail(409, "That " ++ what ++ " already exists.", .{}),
            else => self.failed(r),
        };
    }

    pub fn all(self: *Connection, r: *Request, comptime T: type, comptime sql: []const u8, args: anytype) Error![]T {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        var out: std.ArrayList(T) = .empty;
        while (true) switch (c.sqlite3_step(s)) {
            c.row => {
                var i: c_int = 0;
                try out.append(r.a, try column(r.a, T, s, &i));
            },
            c.done => return out.items,
            else => return self.failed(r),
        };
    }

    pub fn maybe(self: *Connection, r: *Request, comptime T: type, comptime sql: []const u8, args: anytype) Error!?T {
        const s = try self.start(r, sql, args);
        defer _ = c.sqlite3_reset(s);
        switch (c.sqlite3_step(s)) {
            c.row => {
                var i: c_int = 0;
                return try column(r.a, T, s, &i);
            },
            c.done => return null,
            else => return self.failed(r),
        }
    }

    /// One thing, or an answer that it isn't there.
    pub fn one(self: *Connection, r: *Request, comptime what: []const u8, comptime T: type, comptime sql: []const u8, args: anytype) Error!T {
        return try self.maybe(r, T, sql, args) orelse r.fail(404, "That " ++ what ++ " doesn’t exist.", .{});
    }
};

/// Reads the next column, or the next few for a struct.
fn column(a: Allocator, comptime T: type, s: *c.Statement, i: *c_int) Allocator.Error!T {
    switch (T) {
        i64 => {
            defer i.* += 1;
            return c.sqlite3_column_int64(s, i.*);
        },
        bool => return try column(a, i64, s, i) != 0,
        model.Time => return .{ .us = try column(a, i64, s, i) },
        model.Raw => return .{ .text = try column(a, []const u8, s, i) },
        []const u8 => {
            defer i.* += 1;
            const p = c.sqlite3_column_text(s, i.*) orelse return "";
            return a.dupe(u8, p[0..@intCast(c.sqlite3_column_bytes(s, i.*))]);
        },
        // No text and empty text are the same.
        ?[]const u8 => {
            const t = try column(a, []const u8, s, i);
            return if (t.len > 0) t else null;
        },
        ?model.Time, ?bool => {
            if (c.sqlite3_column_type(s, i.*) == c.null_type) {
                i.* += 1;
                return null;
            }
            return try column(a, @typeInfo(T).optional.child, s, i);
        },
        else => {
            const info = @typeInfo(T).@"struct";
            var out: T = undefined;
            inline for (info.field_names, info.field_types) |name, F| @field(out, name) = try column(a, F, s, i);
            return out;
        },
    }
}

/// Text in small letters, for searching.
fn fold(x: *c.Context, _: c_int, args: [*]*c.Value) callconv(.c) void {
    const p = c.sqlite3_value_text(args[0]) orelse return c.sqlite3_result_text(x, "", 0, 0);
    const text = p[0..@intCast(c.sqlite3_value_bytes(args[0]))];
    var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena.deinit();
    const out = rules.lower(arena.allocator(), text) catch return c.sqlite3_result_error_nomem(x);
    // SQLite makes its own copy.
    c.sqlite3_result_text(x, out.ptr, @intCast(out.len), -1);
}
