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

fn percentile(samples: []u64, percent: usize) u64 {
    for (1..samples.len) |index| {
        var cursor = index;
        while (cursor > 0 and samples[cursor] < samples[cursor - 1]) : (cursor -= 1) {
            const previous = samples[cursor - 1];
            samples[cursor - 1] = samples[cursor];
            samples[cursor] = previous;
        }
    }
    const index = ((samples.len - 1) * percent + 99) / 100;
    return samples[index];
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const latency_rounds: usize = 51;
    const latency_iterations: usize = 100_000;
    var latency_samples: [latency_rounds]u64 = undefined;
    for (0..latency_rounds) |round| {
        var latency_queue = ringbuf.RingBuffer(u64, 1024).init();
        const started = std.Io.Clock.awake.now(io);
        for (0..latency_iterations) |index| {
            if (!latency_queue.push(index)) return error.LatencyQueueUnexpectedlyFull;
            _ = latency_queue.pop() orelse return error.LatencyQueueUnexpectedlyEmpty;
        }
        latency_samples[round] = @intCast(started.untilNow(io, .awake).toNanoseconds());
    }
    const p50_ns = percentile(latency_samples[0..], 50);
    const p99_ns = percentile(latency_samples[0..], 99);
    std.debug.print(
        "Single-thread latency: p50={d:.2} ns/pair p99={d:.2} ns/pair throughput_p50={d:.0} pairs/s (samples=51)\n",
        .{
            @as(f64, @floatFromInt(p50_ns)) / @as(f64, @floatFromInt(latency_iterations)),
            @as(f64, @floatFromInt(p99_ns)) / @as(f64, @floatFromInt(latency_iterations)),
            @as(f64, @floatFromInt(latency_iterations)) * 1_000_000_000.0 / @as(f64, @floatFromInt(p50_ns)),
        },
    );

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

    var batch_queue = ringbuf.RingBuffer(u64, 1024).init();
    var batch_input: [32]u64 = undefined;
    var batch_output: [32]u64 = undefined;
    const batch_started = std.Io.Clock.awake.now(io);
    for (0..iterations / batch_input.len) |batch_index| {
        for (0..batch_input.len) |index| {
            batch_input[index] = @intCast(batch_index * batch_input.len + index);
        }
        if (batch_queue.pushSlice(&batch_input) != batch_input.len) {
            return error.BatchQueueUnexpectedlyFull;
        }
        if (batch_queue.popSlice(&batch_output) != batch_output.len) {
            return error.BatchQueueUnexpectedlyEmpty;
        }
        for (batch_input, batch_output) |sent, received| {
            if (sent != received) return error.BatchQueueDataMismatch;
        }
    }
    const batch_elapsed: u64 = @intCast(batch_started.untilNow(io, .awake).toNanoseconds());
    const batch_throughput = @as(f64, @floatFromInt(iterations)) * 1_000_000_000.0 /
        @as(f64, @floatFromInt(batch_elapsed));
    std.debug.print(
        "Single-thread batch queue: {d} items in {d} ns ({d:.0} items/s, batch=32)\\n",
        .{ iterations, batch_elapsed, batch_throughput },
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
