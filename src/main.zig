const std = @import("std");
const ringbuf = @import("root.zig");

const iterations: usize = 5_000_000;

pub fn main() !void {
    var rb = ringbuf.RingBuffer(u64, 1024).init();
    var ring_timer = try std.time.Timer.start();

    for (0..iterations) |i| {
        if (!rb.push(i)) return error.RingBufferUnexpectedlyFull;
        _ = rb.pop() orelse return error.RingBufferUnexpectedlyEmpty;
    }

    const ring_elapsed = ring_timer.read();
    std.debug.print(
        "RingBuffer: {d} push/pop pairs in {d} ns ({d:.2} ns/pair)\n",
        .{ iterations, ring_elapsed, @as(f64, @floatFromInt(ring_elapsed)) / @as(f64, @floatFromInt(iterations)) },
    );

    var arena = try ringbuf.Arena.init(std.heap.page_allocator, 4096);
    defer arena.deinit();

    const allocator = arena.allocator();
    var arena_timer = try std.time.Timer.start();

    for (0..iterations) |i| {
        const bytes = try allocator.alloc(u8, 64);
        bytes[0] = @truncate(i);
        arena.reset();
    }

    const arena_elapsed = arena_timer.read();
    std.debug.print(
        "Arena: {d} allocations of 64 bytes in {d} ns ({d:.2} ns/allocation)\n",
        .{ iterations, arena_elapsed, @as(f64, @floatFromInt(arena_elapsed)) / @as(f64, @floatFromInt(iterations)) },
    );
}
