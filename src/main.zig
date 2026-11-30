const std = @import("std");
const ringbuf = @import("ringbuf");

const iterations: usize = 5_000_000;

const ConcurrentBench = struct {
    queue: *ringbuf.RingBuffer(u64, 1024),
    count: u64,
    stop: std.atomic.Value(bool),
};

fn concurrentProducer(ctx: *ConcurrentBench) void {
    var value: u64 = 0;
    while (value < ctx.count and !ctx.stop.load(.acquire)) {
        if (ctx.queue.push(value)) {
            value += 1;
        } else {
            std.atomic.spinLoopHint();
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var rb = ringbuf.RingBuffer(u64, 1024).init();
    const ring_started = std.Io.Clock.awake.now(io);

    for (0..iterations) |i| {
        if (!rb.push(i)) return error.RingBufferUnexpectedlyFull;
        _ = rb.pop() orelse return error.RingBufferUnexpectedlyEmpty;
    }

    const ring_elapsed: u64 = @intCast(ring_started.untilNow(io, .awake).toNanoseconds());
    std.debug.print(
        "Single-thread queue: {d} push/pop pairs in {d} ns ({d:.2} ns/pair)\n",
        .{ iterations, ring_elapsed, @as(f64, @floatFromInt(ring_elapsed)) / @as(f64, @floatFromInt(iterations)) },
    );

    var concurrent_queue = ringbuf.RingBuffer(u64, 1024).init();
    var ctx = ConcurrentBench{
        .queue = &concurrent_queue,
        .count = iterations,
        .stop = std.atomic.Value(bool).init(false),
    };
    const producer = try std.Thread.spawn(.{}, concurrentProducer, .{&ctx});
    const concurrent_started = std.Io.Clock.awake.now(io);

    var expected: u64 = 0;
    var ordered = true;
    while (expected < ctx.count) {
        if (concurrent_started.untilNow(io, .awake).toNanoseconds() > 60_000_000_000) {
            ctx.stop.store(true, .release);
            producer.join();
            return error.ConcurrentBenchmarkTimedOut;
        }
        if (concurrent_queue.pop()) |value| {
            if (value != expected) ordered = false;
            expected += 1;
        } else {
            std.atomic.spinLoopHint();
        }
    }
    producer.join();
    if (!ordered) return error.ConcurrentQueueDataMismatch;

    const concurrent_elapsed: u64 = @intCast(concurrent_started.untilNow(io, .awake).toNanoseconds());
    const throughput = @as(f64, @floatFromInt(iterations)) * 1_000_000_000.0 /
        @as(f64, @floatFromInt(concurrent_elapsed));
    std.debug.print(
        "SPSC concurrent: {d} items in {d} ns ({d:.0} items/s)\n",
        .{ iterations, concurrent_elapsed, throughput },
    );

    var arena = try ringbuf.Arena.init(std.heap.page_allocator, 4096);
    defer arena.deinit();

    const allocator = arena.allocator();
    const arena_started = std.Io.Clock.awake.now(io);

    for (0..iterations) |i| {
        const bytes = try allocator.alloc(u8, 64);
        bytes[0] = @truncate(i);
        arena.reset();
    }

    const arena_elapsed: u64 = @intCast(arena_started.untilNow(io, .awake).toNanoseconds());
    std.debug.print(
        "Arena: {d} allocations of 64 bytes in {d} ns ({d:.2} ns/allocation)\n",
        .{ iterations, arena_elapsed, @as(f64, @floatFromInt(arena_elapsed)) / @as(f64, @floatFromInt(iterations)) },
    );
}
