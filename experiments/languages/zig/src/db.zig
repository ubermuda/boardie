//! The two databases, with one way to ask them something.
//!
//! SQL is written once, with ?1 for the first value. Where the databases differ, it is a pair:
//! .{ .sqlite = "...", .postgres = "..." }, with $1 in the second one.
const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");
const postgres = @import("postgres.zig");
const Request = @import("rules.zig").Request;
pub const Error = Request.Error;

/// Binary data, such as the hash of a key.
pub const Blob = struct { bytes: []const u8 };

fn lite(comptime sql: anytype) [:0]const u8 {
    return if (@typeInfo(@TypeOf(sql)) == .@"struct") sql.sqlite else sql;
}

pub fn post(comptime sql: anytype) [:0]const u8 {
    if (@typeInfo(@TypeOf(sql)) == .@"struct") return sql.postgres;
    return comptime text: {
        @setEvalBranchQuota(100_000);
        var out: [sql.len:0]u8 = undefined;
        for (sql, &out) |c, *o| o.* = if (c == '?') '$' else c;
        const done = out;
        break :text &done;
    };
}

pub const Connection = union(enum) {
    sqlite: sqlite.Connection,
    postgres: postgres.Connection,

    /// Opens a database at an address such as sqlite:/data/boardie.db or postgres://user@host/name.
    pub fn open(gpa: Allocator, address: [:0]const u8, writes: bool) error{Closed}!Connection {
        if (std.mem.cutPrefix(u8, address, "sqlite:")) |path| return .{ .sqlite = try .open(gpa, address[address.len - path.len ..], writes) };
        return .{ .postgres = try .open(gpa, address) };
    }

    /// Starts a transaction to change something.
    pub fn change(self: *Connection, r: *Request) Error!void {
        switch (self.*) {
            .sqlite => |*c| _ = try c.run(r, "BEGIN IMMEDIATE", .{}),
            .postgres => |*c| try c.begin(r, "BEGIN"),
        }
    }

    /// Starts reads that all see the same moment.
    pub fn look(self: *Connection, r: *Request) Error!void {
        switch (self.*) {
            .sqlite => |*c| _ = try c.run(r, "BEGIN", .{}),
            .postgres => |*c| try c.begin(r, "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"),
        }
    }

    pub fn commit(self: *Connection, r: *Request) Error!void {
        switch (self.*) {
            .sqlite => |*c| _ = try c.run(r, "COMMIT", .{}),
            .postgres => |*c| try c.end(r, "COMMIT"),
        }
    }

    pub fn undo(self: *Connection, r: *Request) Error!void {
        switch (self.*) {
            .sqlite => |*c| _ = try c.run(r, "ROLLBACK", .{}),
            .postgres => |*c| try c.end(r, "ROLLBACK"),
        }
    }

    /// Runs several statements that take nothing and return nothing.
    pub fn script(self: *Connection, r: *Request, sql: [:0]const u8) Error!void {
        return switch (self.*) {
            inline else => |*c| c.script(r, sql),
        };
    }

    /// Runs a statement and returns how many rows it changed.
    pub fn run(self: *Connection, r: *Request, comptime sql: anytype, args: anytype) Error!usize {
        return switch (self.*) {
            .sqlite => |*c| c.run(r, comptime lite(sql), args),
            .postgres => |*c| c.run(r, comptime post(sql), args),
        };
    }

    /// Runs SQL that isn't part of the program. All values are text, or nothing.
    pub fn texts(self: *Connection, r: *Request, sql: [:0]const u8, args: []const ?[:0]const u8) Error![]const []const ?[:0]const u8 {
        return switch (self.*) {
            inline else => |*c| c.texts(r, sql, args),
        };
    }

    pub fn close(self: *Connection) void {
        switch (self.*) {
            inline else => |*c| c.close(),
        }
    }

    /// Adds a row about something that may be there already.
    pub fn insert(self: *Connection, r: *Request, comptime what: []const u8, comptime sql: anytype, args: anytype) Error!void {
        return switch (self.*) {
            .sqlite => |*c| c.insert(r, what, comptime lite(sql), args),
            .postgres => |*c| c.insert(r, what, comptime post(sql), args),
        };
    }

    pub fn all(self: *Connection, r: *Request, comptime T: type, comptime sql: anytype, args: anytype) Error![]T {
        return switch (self.*) {
            .sqlite => |*c| c.all(r, T, comptime lite(sql), args),
            .postgres => |*c| c.all(r, T, comptime post(sql), args),
        };
    }

    pub fn maybe(self: *Connection, r: *Request, comptime T: type, comptime sql: anytype, args: anytype) Error!?T {
        return switch (self.*) {
            .sqlite => |*c| c.maybe(r, T, comptime lite(sql), args),
            .postgres => |*c| c.maybe(r, T, comptime post(sql), args),
        };
    }

    /// One thing, or an answer that it isn't there.
    pub fn one(self: *Connection, r: *Request, comptime what: []const u8, comptime T: type, comptime sql: anytype, args: anytype) Error!T {
        return try self.maybe(r, T, sql, args) orelse r.fail(404, "That " ++ what ++ " doesn’t exist.", .{});
    }
};
