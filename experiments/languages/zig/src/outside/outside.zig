//! Everything that asks another server: pages, programs, sign-in providers, files on S3, and email.
pub const apart = @import("apart.zig");
pub const fetch = @import("fetch.zig");
pub const page = @import("page.zig");
pub const s3 = @import("s3.zig");
pub const smtp = @import("smtp.zig");
pub const titles = @import("titles.zig");

test {
    _ = apart;
    _ = fetch;
    _ = page;
    _ = s3;
    _ = smtp;
    _ = titles;
    _ = @import("fuzz.zig");
}
