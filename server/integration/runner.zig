const std = @import("std");
const h = @import("h.zig");
pub fn run(init: std.process.Init.Minimal, comptime modules: anytype) !void {
    const args = try init.args.toSlice(std.heap.page_allocator);
    var failed: usize = 0;
    var ran: usize = 0;
    @setEvalBranchQuota(500000);
    inline for (modules) |m| {
        inline for (comptime std.meta.declarations(m)) |d| {
            if (comptime std.mem.startsWith(u8, d, "Test")) {
                if (args.len > 1 and h.eq(args[1], "--list")) {
                    const line = d ++ "\n";
                    if (h.c.write(1, line.ptr, line.len) != line.len) return error.List;
                } else if (args.len == 1 or want(args[1..], d)) {
                    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
                    defer arena.deinit();
                    h.a = arena.allocator();
                    h.postgres = h.eq(h.env("BOARDIE_TEST_DATABASE"), "postgres");
                    defer h.cleanup();
                    ran += 1;
                    std.debug.print("{s} ... ", .{d});
                    if (@field(m, d)()) |_| {
                        std.debug.print("ok\n", .{});
                    } else |err| {
                        failed += 1;
                        std.debug.print("FAILED {s}: {t}\n", .{ d, err });
                        if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                    }
                }
            }
        }
    }
    if (args.len > 1 and h.eq(args[1], "--list")) return;
    if (failed > 0 or ran == 0 or (args.len > 1 and ran != args.len - 1)) return error.Suite;
}
fn want(args: anytype, name: h.S) bool {
    for (args) |arg| if (h.eq(arg, name)) return true;
    return false;
}
