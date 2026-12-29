//! Gets the picture that somebody keeps at Gravatar for their email address. It only asks when a person
//! wants that, and browsers never do it themselves.
const std = @import("std");
const rules = @import("rules.zig");
const Fetch = @import("outside").fetch.Fetch;
const R = *rules.Request;
const E = rules.Request.Error;

/// The file for an email address, which leaves the server only as a hash. The caller checks that it is a
/// picture. `at` has no slash at its end.
pub fn picture(fetch: *Fetch, r: R, at: []const u8, email: []const u8, teams: bool) E![]const u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(try std.ascii.allocLowerString(r.a, email), &hash, .{});
    // Without d=404 it makes up a picture. Any rating will do, since it is their own.
    const first = try r.print("{s}/{x}?s=512&d=404&r=x", .{ at, &hash });
    var url = first;
    const until = std.Io.Clock.awake.now(r.io).addDuration(.fromSeconds(10));
    for (0..4) |_| {
        const left = std.Io.Clock.awake.now(r.io).durationTo(until).toSeconds();
        const answer = fetch.get(r.a, .{ .url = url, .accept = "image/*", .follow = false, .limit = 5 << 20, .seconds = @max(left, 1) }) catch |e| switch (e) {
            error.TooLarge => return r.fail(422, "That Gravatar is too large.", .{}),
            else => return silent(r, teams),
        };
        switch (answer.status) {
            200 => return answer.body,
            301, 302, 303, 307, 308 => url = try near(r.a, first, url, answer.location) orelse return silent(r, teams),
            404 => return r.fail(422, "Gravatar has no picture for {s}.", .{email}),
            else => return r.fail(424, "Gravatar gave no useful answer. Try again later.", .{}),
        }
    }
    return silent(r, teams);
}

fn silent(r: R, teams: bool) E {
    // The server isn't theirs to check then.
    if (teams) return r.fail(424, "Gravatar can’t be reached. Try again later.", .{});
    return r.fail(424, "Gravatar can’t be reached. Check the server’s internet connection, or try again later.", .{});
}

/// Where a redirect leads, if that is the same place or below it, so that nobody can point the server
/// somewhere else.
fn near(a: std.mem.Allocator, first: []const u8, from: []const u8, location: []const u8) std.mem.Allocator.Error!?[]const u8 {
    var room = try a.alloc(u8, from.len + location.len * 2 + 64);
    @memcpy(room[0..location.len], location);
    const base = std.Uri.parse(from) catch return null;
    const to = base.resolveInPlace(location.len, &room) catch return null;
    const start = std.Uri.parse(first) catch return null;
    var b: [2][std.Io.net.HostName.max_len]u8 = undefined;
    const was = (std.Io.net.HostName.fromUri(start, &b[0]) catch return null).bytes;
    const is = (std.Io.net.HostName.fromUri(to, &b[1]) catch return null).bytes;
    if (!std.mem.eql(u8, to.scheme, start.scheme) or to.port != start.port) return null;
    if (!std.ascii.eqlIgnoreCase(is, was) and !(is.len > was.len and is[is.len - was.len - 1] == '.' and std.ascii.endsWithIgnoreCase(is, was))) return null;
    return try std.fmt.allocPrint(a, "{f}", .{to.fmt(.all)});
}

test near {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const first = "https://gravatar.com/avatar/ab?s=512";
    for ([_][2][]const u8{
        .{ "https://secure.gravatar.com/avatar/ab?s=512", "https://secure.gravatar.com/avatar/ab?s=512" },
        .{ "https://GRAVATAR.com/x", "https://GRAVATAR.com/x" },
        .{ "/other", "https://gravatar.com/other" },
    }) |x| try t.expectEqualStrings(x[1], (try near(arena.allocator(), first, first, x[0])).?);
    for ([_][]const u8{ "http://gravatar.com/x", "https://gravatar.com:8443/x", "https://notgravatar.com/x", "https://gravatar.com.example.com/x", "https://127.0.0.1/x", "file:///etc/passwd", "https://gravatar.com@example.com/x" }) |bad|
        try t.expectEqual(null, try near(arena.allocator(), first, first, bad));
}
