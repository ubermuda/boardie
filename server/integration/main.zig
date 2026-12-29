pub fn main(init: @import("std").process.Init.Minimal) !void {
    try @import("runner.zig").run(init, .{ @import("teams.zig"), @import("access.zig"), @import("clients.zig"), @import("files.zig"), @import("speed.zig") });
}
