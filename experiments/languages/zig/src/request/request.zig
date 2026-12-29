//! Reads what others send to this server, but what comes along with it, which is in body.
const head = @import("head.zig");
const scan = @import("scan.zig");

pub const Headers = head.Headers;
pub const clear = head.clear;
pub const Query = @import("query.zig").Query;
pub const Scan = scan.Scan;
pub const max_head = scan.max_head;
pub const max_small = scan.max_small;
pub const Patient = @import("patient.zig").Patient;
pub const form = @import("form.zig");

test {
    _ = head;
    _ = scan;
    _ = Patient;
    _ = form;
    _ = @import("fuzz.zig");
}
