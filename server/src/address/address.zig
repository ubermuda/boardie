//! Addresses on a network, and those of pages.
pub const network = @import("network.zig");
pub const url = @import("url.zig");

test {
    _ = network;
    _ = url;
    _ = @import("fuzz.zig");
}
