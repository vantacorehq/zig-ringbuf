const std = @import("std");
const ringbuf = @import("root.zig");

pub fn main() !void {
    const out = std.io.getStdOut().writer();
    try out.print("zig-ringbuf ready\n", .{});

    var rb = ringbuf.RingBuffer(u64, 16).init();
    _ = rb.push(42);
    try out.print("popped: {d}\n", .{rb.pop().?});
}
