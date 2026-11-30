const std = @import("std");
const ringbuf = @import("root.zig");

const iterations: usize = 1_000_000;

pub fn main() !void {
    const out = std.io.getStdOut().writer();

    var rb = ringbuf.RingBuffer(u64, 1024).init();
    var ring_timer = try std.time.Timer.start();

    var i: usize = 0;
    while (i < iterations) : (i += 1) {
        if (!rb.push(@intCast(i))) return error.RingBufferUnexpectedlyFull;
        _ = rb.pop() orelse return error.RingBufferUnexpectedlyEmpty;
    }

    const ring_elapsed = ring_timer.read();
    try out.print(
        "RingBuffer: {d} push/pop pairs in {d} ns ({d} ns/pair)\n",
        .{ iterations, ring_elapsed, ring_elapsed / iterations },
    );

    var arena = try ringbuf.Arena.init(std.heap.page_allocator, 4096);
    defer arena.deinit();

    const allocator = arena.allocator();
    var arena_timer = try std.time.Timer.start();

    i = 0;
    while (i < iterations) : (i += 1) {
        const bytes = try allocator.alloc(u8, 64);
        bytes[0] = @truncate(i);
        arena.reset();
    }

    const arena_elapsed = arena_timer.read();
    try out.print(
        "Arena: {d} allocations of 64 bytes in {d} ns ({d} ns/allocation)\n",
        .{ iterations, arena_elapsed, arena_elapsed / iterations },
    );
}
