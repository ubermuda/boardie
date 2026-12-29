const std = @import("std");
const Smith = std.testing.Smith;
const odd = @import("odd");
const network = @import("network.zig");
const url = @import("url.zig");

const words = [_][]const u8{ "http:", "https:", "//", "/", "..", ".", "?", "#", "@", ":", "[", "]", "%25", "%2F", "%", "::", "::1", "127.0.0.1", "1.2.3.4", "example.com", "co.uk", "99999", "::ffff:", "/24", "/129", ",", "ffff:", "é" };

test "fuzz links" {
    try std.testing.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var rooms: [2][400]u8 = undefined;
            const u = url.Url.parse(a, odd.mix(s, &rooms[0], &words)) catch |e| return if (e == error.OutOfMemory) e;
            _ = u.at();
            _ = try u.escapedPath(a);
            // Nothing writes or follows those with a password.
            if (u.user) return;
            const text = try u.text(a);
            // What it writes, it reads as the same. As in Go, that isn't so for the zone of an address, or
            // without a host, and links with those lead nowhere.
            if (u.host.len > 0 and std.mem.findScalar(u8, u.host, '%') == null) {
                errdefer std.debug.print("{f}\n", .{std.zig.fmtString(text)});
                try std.testing.expectEqualStrings(text, try (try url.Url.parse(a, text)).text(a));
            }
            const to = u.resolve(a, odd.mix(s, &rooms[1], &words)) catch |e| return if (e == error.OutOfMemory) e;
            if (!to.user) _ = try to.text(a);
        }
    }.f, .{});
}

test "fuzz addresses" {
    try std.testing.fuzz({}, struct {
        fn f(_: void, s: *Smith) !void {
            var room: [200]u8 = undefined;
            const x = odd.mix(s, &room, &words);
            _ = network.site(x);
            _ = network.withoutPort(x);
            _ = url.six(x);
            _ = url.four(x);
            if (network.Address.parse(x)) |a| {
                var b: [100]u8 = undefined;
                const again = network.Address.parse(try std.fmt.bufPrint(&b, "{f}", .{a})) orelse return error.CannotReadItsOwn;
                try std.testing.expect(a.eql(again));
                _ = a.special();
                _ = a.loopback();
                if (network.Range.parse(x)) |r| try std.testing.expect(r.has(a));
            } else if (network.Range.parse(x)) |r| try std.testing.expect(r.has(r.a));
            const n: network.Network = .{ .https = false, .host = "a", .hostname = "a", .proxies = &.{network.Range.parse("127.0.0.0/8").?}, .gateways = &.{.v4(.{ 172, 17, 0, 1 })} };
            const v: network.Visit = .{ .peer = .v4(.{ 127, 0, 0, 1 }), .host = x, .forwarded_for = x, .forwarded = s.value(bool) };
            _ = n.client(v);
            _ = n.notLocal(v);
        }
    }.f, .{});
}
