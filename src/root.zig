const std = @import("std");
const Atomic = std.atomic.Value;
const Allocator = std.mem.Allocator;

/// Single-producer, single-consumer ring buffer.
/// Capacity must be a power of two; one slot is reserved to distinguish full from empty.
pub fn RingBuffer(comptime T: type, comptime capacity: usize) type {
    if (comptime capacity < 2 or !std.math.isPowerOfTwo(capacity)) {
        @compileError("capacity must be a power of two and at least 2");
    }

    return struct {
        const Self = @This();
        const mask: usize = capacity - 1;

        buffer: [capacity]T = undefined,
        head: Atomic(usize) = Atomic(usize).init(0),
        tail: Atomic(usize) = Atomic(usize).init(0),

        pub fn init() Self {
            return .{};
        }

        pub fn push(self: *Self, value: T) bool {
            const head = self.head.load(.unordered);
            const next = (head + 1) & mask;
            if (next == self.tail.load(.acquire)) return false;
            self.buffer[head] = value;
            self.head.store(next, .release);
            return true;
        }

        pub fn pop(self: *Self) ?T {
            const tail = self.tail.load(.unordered);
            if (tail == self.head.load(.acquire)) return null;
            const value = self.buffer[tail];
            self.tail.store((tail + 1) & mask, .release);
            return value;
        }

        pub fn len(self: *const Self) usize {
            const head = self.head.load(.unordered);
            const tail = self.tail.load(.unordered);
            return (head -% tail) & mask;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.head.load(.acquire) == self.tail.load(.acquire);
        }
    };
}

/// Bump arena backed by a caller-selected allocator.
pub const Arena = struct {
    underlying: Allocator,
    buffer: []u8,
    offset: usize = 0,

    pub fn init(underlying: Allocator, size: usize) !Arena {
        return .{
            .underlying = underlying,
            .buffer = try underlying.alloc(u8, size),
        };
    }

    pub fn deinit(self: *Arena) void {
        self.underlying.free(self.buffer);
        self.* = undefined;
    }

    pub fn reset(self: *Arena) void {
        self.offset = 0;
    }

    pub fn allocator(self: *Arena) Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .free = free,
                .remap = remap,
            },
        };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, _: usize) ?[*]u8 {
        const self: *Arena = @ptrCast(@alignCast(ctx));
        const aligned = std.mem.alignForward(usize, self.offset, alignment.toByteUnits());
        const end = std.math.add(usize, aligned, len) catch return null;
        if (end > self.buffer.len) return null;
        const ptr = self.buffer.ptr + aligned;
        self.offset = end;
        return ptr;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn free(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize) void {}

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }
};

test "ring buffer push and pop" {
    var rb = RingBuffer(u32, 8).init();
    try std.testing.expect(rb.push(10));
    try std.testing.expect(rb.push(20));
    try std.testing.expectEqual(@as(usize, 2), rb.len());
    try std.testing.expectEqual(@as(?u32, 10), rb.pop());
    try std.testing.expectEqual(@as(?u32, 20), rb.pop());
    try std.testing.expect(rb.pop() == null);
    try std.testing.expect(rb.isEmpty());
}

test "ring buffer full and wraparound" {
    var rb = RingBuffer(u8, 4).init();
    try std.testing.expect(rb.push(1));
    try std.testing.expect(rb.push(2));
    try std.testing.expect(rb.push(3));
    try std.testing.expect(!rb.push(4));
    try std.testing.expectEqual(@as(?u8, 1), rb.pop());
    try std.testing.expect(rb.push(4));
    try std.testing.expectEqual(@as(?u8, 2), rb.pop());
    try std.testing.expectEqual(@as(?u8, 3), rb.pop());
    try std.testing.expectEqual(@as(?u8, 4), rb.pop());
}

test "arena allocator" {
    var arena = try Arena.init(std.testing.allocator, 128);
    defer arena.deinit();

    const a = arena.allocator();
    const bytes = try a.alloc(u8, 64);
    @memset(bytes, 0xAA);
    try std.testing.expectEqual(@as(u8, 0xAA), bytes[0]);

    arena.reset();
    const reused = try a.alloc(u8, 64);
    try std.testing.expectEqual(bytes.ptr, reused.ptr);
}
