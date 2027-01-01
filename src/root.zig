const std = @import("std");

const Atomic = std.atomic.Value;
const Allocator = std.mem.Allocator;

/// A bounded single-producer/single-consumer queue.
///
/// All `capacity` slots are usable. Capacity must be a power of two and at
/// least 2. Exactly one thread may call push; exactly one other thread may
/// call pop. The queue is not MPSC/MPMC and does not support concurrent reset.
pub fn RingBuffer(comptime T: type, comptime capacity: usize) type {
    if (comptime capacity < 2 or !std.math.isPowerOfTwo(capacity)) {
        @compileError("capacity must be a power of two and at least 2");
    }

    return struct {
        const Self = @This();
        const mask: usize = capacity - 1;

        buffer: [capacity]T = undefined,

        // Separate cache lines prevent producer/consumer cursor ping-pong.
        head: Atomic(usize) align(std.atomic.cache_line) = Atomic(usize).init(0),
        tail: Atomic(usize) align(std.atomic.cache_line) = Atomic(usize).init(0),

        pub fn init() Self {
            return .{};
        }

        /// Enqueue one value. Returns false when the queue is full.
        /// Called only by the producer thread.
        pub fn push(self: *Self, value: T) bool {
            const head = self.head.load(.monotonic);
            const tail = self.tail.load(.acquire);
            if (head -% tail >= capacity) return false;

            self.buffer[head & mask] = value;
            self.head.store(head +% 1, .release);
            return true;
        }

        /// Enqueue as many values as the current free capacity permits.
        /// Returns the number accepted; the caller retains the unaccepted suffix.
        /// Called only by the producer thread.
        pub fn pushSlice(self: *Self, values: []const T) usize {
            const head = self.head.load(.monotonic);
            const tail = self.tail.load(.acquire);
            const used = @min(head -% tail, capacity);
            const count = @min(values.len, capacity - used);
            if (count == 0) return 0;

            for (0..count) |i| {
                self.buffer[(head +% i) & mask] = values[i];
            }
            self.head.store(head +% count, .release);
            return count;
        }

        /// Dequeue as many values as the output slice and current occupancy allow.
        /// Returns the number written. Called only by the consumer thread.
        pub fn popSlice(self: *Self, output: []T) usize {
            const tail = self.tail.load(.monotonic);
            const head = self.head.load(.acquire);
            const available = @min(head -% tail, capacity);
            const count = @min(output.len, available);
            if (count == 0) return 0;

            for (0..count) |i| {
                output[i] = self.buffer[(tail +% i) & mask];
            }
            self.tail.store(tail +% count, .release);
            return count;
        }

        /// Dequeue one value, or return null when the queue is empty.
        /// Called only by the consumer thread.
        pub fn pop(self: *Self) ?T {
            const tail = self.tail.load(.monotonic);
            const head = self.head.load(.acquire);
            if (tail == head) return null;

            const value = self.buffer[tail & mask];
            self.tail.store(tail +% 1, .release);
            return value;
        }

        /// Best-effort occupancy snapshot. Under concurrent use, the result
        /// may already be stale by the time it is returned.
        pub fn len(self: *const Self) usize {
            const head = self.head.load(.acquire);
            const tail = self.tail.load(.acquire);
            return @min(head -% tail, capacity);
        }

        /// Advisory snapshot; not a synchronization primitive.
        pub fn isEmpty(self: *const Self) bool {
            return self.head.load(.acquire) == self.tail.load(.acquire);
        }
    };
}

/// A caller-backed, single-threaded bump allocator.
///
/// Keep the Arena at a stable address after calling allocator(); the returned
/// Allocator stores a pointer to this Arena. Allocations are never moved.
/// Individual frees and resizes are unsupported;
/// use reset() to invalidate all allocations or deinit() to release storage.
/// The backing allocator is used exactly once by init() and once by deinit().
pub const Arena = struct {
    underlying: Allocator,
    buffer: []u8,
    offset: usize = 0,

    pub fn init(underlying: Allocator, size: usize) !Arena {
        if (size == 0) return error.InvalidSize;
        return .{
            .underlying = underlying,
            .buffer = try underlying.alloc(u8, size),
        };
    }

    pub fn deinit(self: *Arena) void {
        self.underlying.free(self.buffer);
        self.* = undefined;
    }

    /// Invalidates every outstanding allocation. Does not clear memory.
    pub fn reset(self: *Arena) void {
        self.offset = 0;
    }

    pub fn used(self: *const Arena) usize {
        return self.offset;
    }

    pub fn capacity(self: *const Arena) usize {
        return self.buffer.len;
    }

    pub fn remaining(self: *const Arena) usize {
        return self.buffer.len - self.offset;
    }

    pub fn allocator(self: *Arena) Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .remap = remap,
                .free = free,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
        const self: *Arena = @ptrCast(@alignCast(ctx));
        const alignment_bytes = alignment.toByteUnits();

        // Align the absolute address, not just the offset: the backing
        // allocator is only required to provide byte alignment for []u8.
        const base = @intFromPtr(self.buffer.ptr);
        const current = std.math.add(usize, base, self.offset) catch return null;
        const alignment_mask = alignment_bytes - 1;
        // alignForward can wrap when adding the alignment padding near the
        // address-space limit. Treat that as allocation failure instead.
        const padded = std.math.add(usize, current, alignment_mask) catch return null;
        const aligned_address = padded & ~alignment_mask;
        const aligned_offset = aligned_address - base;
        const end = std.math.add(usize, aligned_offset, len) catch return null;
        if (end > self.buffer.len) return null;

        self.offset = end;
        return @ptrFromInt(aligned_address);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}
};

test "ring buffer uses every slot and preserves FIFO order" {
    var rb = RingBuffer(u32, 4).init();
    try std.testing.expect(rb.push(10));
    try std.testing.expect(rb.push(20));
    try std.testing.expect(rb.push(30));
    try std.testing.expect(rb.push(40));
    try std.testing.expect(!rb.push(50));
    try std.testing.expectEqual(@as(usize, 4), rb.len());
    try std.testing.expectEqual(@as(?u32, 10), rb.pop());
    try std.testing.expectEqual(@as(?u32, 20), rb.pop());
    try std.testing.expectEqual(@as(?u32, 30), rb.pop());
    try std.testing.expectEqual(@as(?u32, 40), rb.pop());
    try std.testing.expectEqual(@as(?u32, null), rb.pop());
}

test "ring buffer batch operations preserve FIFO across wrap and partial capacity" {
    var rb = RingBuffer(u32, 8).init();
    const first = [_]u32{ 1, 2, 3, 4, 5, 6 };
    try std.testing.expectEqual(@as(usize, 6), rb.pushSlice(&first));
    try std.testing.expectEqual(@as(usize, 0), rb.pushSlice(first[0..0]));

    var prefix: [3]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 3), rb.popSlice(&prefix));
    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, &prefix);

    const second = [_]u32{ 7, 8, 9, 10, 11, 12 };
    try std.testing.expectEqual(@as(usize, 5), rb.pushSlice(&second));
    try std.testing.expectEqual(@as(usize, 0), rb.pushSlice(second[5..]));

    var rest: [8]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 8), rb.popSlice(&rest));
    try std.testing.expectEqualSlices(u32, &.{ 4, 5, 6, 7, 8, 9, 10, 11 }, &rest);
    try std.testing.expectEqual(@as(usize, 0), rb.popSlice(&rest));
    try std.testing.expectEqual(@as(?u32, null), rb.pop());
}

test "empty and blocked batch operations do not publish unchanged cursors" {
    var rb = RingBuffer(u32, 4).init();
    const empty: [0]u32 = .{};
    var output: [4]u32 = undefined;

    const initial_head = rb.head.load(.monotonic);
    const initial_tail = rb.tail.load(.monotonic);
    try std.testing.expectEqual(@as(usize, 0), rb.pushSlice(empty[0..]));
    try std.testing.expectEqual(@as(usize, 0), rb.popSlice(output[0..0]));
    try std.testing.expectEqual(initial_head, rb.head.load(.monotonic));
    try std.testing.expectEqual(initial_tail, rb.tail.load(.monotonic));

    const values = [_]u32{ 1, 2, 3, 4 };
    try std.testing.expectEqual(@as(usize, 4), rb.pushSlice(&values));
    const full_head = rb.head.load(.monotonic);
    try std.testing.expectEqual(@as(usize, 0), rb.pushSlice(&values));
    try std.testing.expectEqual(full_head, rb.head.load(.monotonic));

    try std.testing.expectEqual(@as(usize, 4), rb.popSlice(&output));
    const empty_tail = rb.tail.load(.monotonic);
    try std.testing.expectEqual(@as(usize, 0), rb.popSlice(&output));
    try std.testing.expectEqual(empty_tail, rb.tail.load(.monotonic));
}

test "ring buffer wraps slot indices while cursors keep increasing" {
    var rb = RingBuffer(u8, 2).init();
    for (0..1000) |i| {
        try std.testing.expect(rb.push(@truncate(i)));
        try std.testing.expectEqual(@as(?u8, @truncate(i)), rb.pop());
    }
}

test "ring buffer remains correct across usize cursor wrap" {
    var rb = RingBuffer(u8, 2).init();
    const start = std.math.maxInt(usize) - 1;
    rb.head.store(start, .monotonic);
    rb.tail.store(start, .monotonic);

    try std.testing.expect(rb.push(10));
    try std.testing.expect(rb.push(20));
    try std.testing.expect(!rb.push(30));
    try std.testing.expectEqual(@as(usize, 2), rb.len());
    try std.testing.expectEqual(@as(?u8, 10), rb.pop());
    try std.testing.expectEqual(@as(?u8, 20), rb.pop());
    try std.testing.expectEqual(@as(?u8, null), rb.pop());
}

test "batch operations preserve FIFO across usize cursor wrap" {
    var rb = RingBuffer(u32, 4).init();
    const start = std.math.maxInt(usize) - 2;
    rb.head.store(start, .monotonic);
    rb.tail.store(start, .monotonic);

    const input = [_]u32{ 11, 22, 33, 44 };
    try std.testing.expectEqual(@as(usize, 4), rb.pushSlice(&input));
    try std.testing.expectEqual(@as(usize, 0), rb.pushSlice(&.{}));

    var output: [4]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 4), rb.popSlice(&output));
    try std.testing.expectEqualSlices(u32, &input, &output);
    try std.testing.expectEqual(@as(usize, 0), rb.popSlice(&output));

    try std.testing.expect(rb.push(55));
    try std.testing.expectEqual(@as(?u32, 55), rb.pop());
}

test "ring buffer cursors occupy separate cache lines" {
    const Rb = RingBuffer(u8, 8);
    var rb = Rb.init();
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(&rb.head) % std.atomic.cache_line);
    const head_addr = @intFromPtr(&rb.head);
    const tail_addr = @intFromPtr(&rb.tail);
    try std.testing.expect(tail_addr - head_addr >= std.atomic.cache_line);
}

test "arena aligns absolute addresses after unaligned allocations" {
    var arena = try Arena.init(std.testing.allocator, 512);
    defer arena.deinit();

    const a = arena.allocator();
    const prefix = try a.alloc(u8, 3);
    try std.testing.expectEqual(@as(usize, 3), arena.used());

    const bytes = try a.alignedAlloc(u8, .@"64", 17);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(bytes.ptr) % 64);
    try std.testing.expect(@intFromPtr(bytes.ptr) >= @intFromPtr(prefix.ptr) + 3);
    try std.testing.expect(arena.used() >= 17 + 3);
    try std.testing.expect(arena.used() <= 17 + 3 + 63);
    try std.testing.expect(arena.remaining() < arena.capacity());

    const aligned = try a.alignedAlloc(u8, .@"64", 8);
    try std.testing.expectEqual(@as(usize, 0), @intFromPtr(aligned.ptr) % 64);
}

test "arena exhaustion, reset, and reuse" {
    var arena = try Arena.init(std.testing.allocator, 64);
    defer arena.deinit();

    const a = arena.allocator();
    const first = try a.alloc(u8, 64);
    first[0] = 0xA5;
    try std.testing.expectError(error.OutOfMemory, a.alloc(u8, 1));

    arena.reset();
    const reused = try a.alloc(u8, 64);
    try std.testing.expectEqual(first.ptr, reused.ptr);
    try std.testing.expectEqual(@as(usize, 64), arena.used());
}

test "arena rejects zero capacity" {
    try std.testing.expectError(error.InvalidSize, Arena.init(std.testing.allocator, 0));
}

const SpscStress = struct {
    queue: *RingBuffer(u64, 256),
    count: u64,
    stop: Atomic(bool),
};

fn spscProducer(ctx: *SpscStress) void {
    var value: u64 = 0;
    while (value < ctx.count and !ctx.stop.load(.acquire)) {
        if (ctx.queue.push(value)) {
            value += 1;
        } else {
            std.atomic.spinLoopHint();
        }
    }
}

test "SPSC producer consumer stress preserves every value" {
    const count: u64 = 1_000_000;
    var queue = RingBuffer(u64, 256).init();
    var ctx = SpscStress{
        .queue = &queue,
        .count = count,
        .stop = Atomic(bool).init(false),
    };
    const producer = try std.Thread.spawn(.{}, spscProducer, .{&ctx});
    const started = std.Io.Clock.awake.now(std.testing.io);
    var expected: u64 = 0;
    var ordered = true;
    while (expected < count) {
        if (started.untilNow(std.testing.io, .awake).toNanoseconds() > 30_000_000_000) {
            ctx.stop.store(true, .release);
            producer.join();
            return error.SpscStressTimedOut;
        }
        if (queue.pop()) |value| {
            if (value != expected) ordered = false;
            expected += 1;
        } else {
            std.atomic.spinLoopHint();
        }
    }
    producer.join();
    try std.testing.expect(ordered);
}

const SpscBatchStress = struct {
    queue: *RingBuffer(u64, 256),
    count: u64,
    stop: Atomic(bool),
};

fn spscBatchProducer(ctx: *SpscBatchStress) void {
    var next: u64 = 0;
    var batch: [32]u64 = undefined;
    while (next < ctx.count and !ctx.stop.load(.acquire)) {
        const remaining = ctx.count - next;
        const length: usize = @intCast(@min(remaining, @as(u64, batch.len)));
        for (0..length) |index| {
            batch[index] = next + @as(u64, @intCast(index));
        }
        const accepted = ctx.queue.pushSlice(batch[0..length]);
        next += accepted;
        if (accepted == 0) std.atomic.spinLoopHint();
    }
}

test "SPSC batch producer and consumer preserve sequence under wraparound" {
    const count: u64 = 1_000_000;
    var queue = RingBuffer(u64, 256).init();
    var ctx = SpscBatchStress{
        .queue = &queue,
        .count = count,
        .stop = Atomic(bool).init(false),
    };
    const producer = try std.Thread.spawn(.{}, spscBatchProducer, .{&ctx});
    const started = std.Io.Clock.awake.now(std.testing.io);
    var expected: u64 = 0;
    var output: [17]u64 = undefined;
    while (expected < count) {
        if (started.untilNow(std.testing.io, .awake).toNanoseconds() > 30_000_000_000) {
            ctx.stop.store(true, .release);
            producer.join();
            return error.SpscBatchStressTimedOut;
        }
        const received = queue.popSlice(&output);
        if (received == 0) {
            std.atomic.spinLoopHint();
            continue;
        }
        for (output[0..received]) |value| {
            if (value != expected) {
                ctx.stop.store(true, .release);
                producer.join();
                return error.SpscBatchSequenceMismatch;
            }
            expected += 1;
        }
    }
    producer.join();
    try std.testing.expectEqual(@as(u64, count), expected);
    try std.testing.expectEqual(@as(usize, 0), queue.len());
}

test "ring buffer preserves FIFO order across usize cursor wraparound" {
    var rb = RingBuffer(u64, 4).init();
    const initial = std.math.maxInt(usize) - 1;
    rb.head.store(initial, .monotonic);
    rb.tail.store(initial, .monotonic);

    try std.testing.expect(rb.push(101));
    try std.testing.expect(rb.push(202));
    try std.testing.expect(rb.push(303));
    try std.testing.expect(rb.push(404));
    try std.testing.expect(!rb.push(505));
    try std.testing.expectEqual(@as(usize, 4), rb.len());

    try std.testing.expectEqual(@as(?u64, 101), rb.pop());
    try std.testing.expectEqual(@as(?u64, 202), rb.pop());
    try std.testing.expectEqual(@as(?u64, 303), rb.pop());
    try std.testing.expectEqual(@as(?u64, 404), rb.pop());
    try std.testing.expectEqual(@as(?u64, null), rb.pop());
    try std.testing.expectEqual(@as(usize, 0), rb.len());
}


test "randomized queue operations match a bounded reference model" {
    var queue = RingBuffer(u64, 16).init();
    var reference: [16]u64 = undefined;
    var read_index: usize = 0;
    var write_index: usize = 0;
    var count: usize = 0;
    var state: u64 = 0x9e3779b97f4a7c15;

    for (0..50_000) |step| {
        state = state *% 0x5851f42d4c957f2d +% 0x14057b7ef767814f;
        if ((state >> 63) != 0) {
            const value = state ^ @as(u64, @intCast(step));
            const accepted = queue.push(value);
            if (count == reference.len) {
                try std.testing.expect(!accepted);
            } else {
                try std.testing.expect(accepted);
                reference[write_index] = value;
                write_index = (write_index + 1) & (reference.len - 1);
                count += 1;
            }
        } else {
            const actual = queue.pop();
            if (count == 0) {
                try std.testing.expectEqual(@as(?u64, null), actual);
            } else {
                try std.testing.expectEqual(@as(?u64, reference[read_index]), actual);
                read_index = (read_index + 1) & (reference.len - 1);
                count -= 1;
            }
        }
        try std.testing.expectEqual(count, queue.len());
        try std.testing.expectEqual(count == 0, queue.isEmpty());
    }

    while (count != 0) {
        try std.testing.expectEqual(@as(?u64, reference[read_index]), queue.pop());
        read_index = (read_index + 1) & (reference.len - 1);
        count -= 1;
    }
    try std.testing.expectEqual(@as(?u64, null), queue.pop());
}
