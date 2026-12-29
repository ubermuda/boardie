//! Takes a file that comes in a form, without keeping it in memory.
const std = @import("std");
const Io = std.Io;
const rules = @import("rules.zig");
const form = @import("request").form;
const Files = @import("files.zig").Files;
const Draft = @import("files.zig").Draft;
const R = *rules.Request;
const E = rules.Request.Error;

pub const Form = struct { id: []const u8, name: []const u8, file: Draft };

pub const Problem = E || error{ TooLarge, Gone };

/// Reads the whole form. The caller drops the file.
pub fn read(r: R, in: *Io.Reader, content_type: []const u8, files: *Files, most: u64) Problem!Form {
    var to: To = .{ .r = r, .files = files };
    errdefer if (to.file) |*f| f.drop(r.io);
    const x = form.read(r.a, in, content_type, &to, most) catch |e| return switch (e) {
        error.NotAForm => r.fail(422, "Send a form with the file in the field “file”.", .{}),
        error.WriteFailed => r.internal("saving a file: {t}", .{to.writer.err.?}),
        error.ReadFailed => error.Gone,
        else => |other| other,
    };
    return .{ .id = x.id, .name = x.name, .file = to.file.? };
}

const To = struct {
    r: R,
    files: *Files,
    file: ?Draft = null,
    writer: Io.File.Writer = undefined,
    room: [32 << 10]u8 = undefined,

    pub const Error = E;

    pub fn start(t: *To) E!*Io.Writer {
        t.file = try t.files.draft(t.r);
        t.writer = t.file.?.file.writerStreaming(t.r.io, &t.room);
        return &t.writer.interface;
    }
};
