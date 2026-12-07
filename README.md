<p align="center">
  <img src="banner.svg" alt="zig-ringbuf — bounded SPSC queue and arena allocator" width="100%">
</p>

# zig-ringbuf

**Two dependency-free Zig primitives: a bounded SPSC ring buffer and a caller-backed bump arena.**

The queue and allocator are separate modules in one package. The queue provides bounded producer/consumer operations with acquire/release publication; the arena provides aligned allocation from one caller-selected backing region.

## Requirements

- Zig **0.17.1**, pinned in CI.
- No third-party packages or runtime dependencies.

Zig is pre-1.0 and standard-library/build APIs can change between releases. The compiler version is therefore an explicit compatibility target.

## Package layout

- `src/root.zig` — importable library module and unit tests.
- `src/main.zig` — benchmark executable.
- `build.zig` and `build.zig.zon` — package and build definitions.

## Import the package

```sh
zig fetch --save https://github.com/vantacorehq/zig-ringbuf/archive/refs/heads/main.tar.gz
```

In the consumer build script:

```zig
const dep = b.dependency("zig_ringbuf", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("ringbuf", dep.module("ringbuf"));
```

Use the queue:

```zig
const ringbuf = @import("ringbuf");

var queue = ringbuf.RingBuffer(u64, 1024).init();
if (!queue.push(42)) return error.QueueFull;
const value = queue.pop(); // ?u64

// Batch operations amortize cursor publication across many values.
const batch = [_]u64{ 10, 11, 12, 13 };
const accepted = queue.pushSlice(&batch); // 0..batch.len
var output: [8]u64 = undefined;
const received = queue.popSlice(&output); // 0..output.len
_ = .{ accepted, received, value };
```

## SPSC queue contract

- `RingBuffer(T, capacity)` is a bounded single-producer/single-consumer FIFO.
- Capacity must be a power of two and at least 2.
- All slots are usable. Full detection uses the wrapping distance between monotonic cursors; slot selection uses a power-of-two mask.
- Exactly one producer may call `push` and one consumer may call `pop`. MPSC and MPMC use are unsupported.
- Producer publication uses a release store to `head`; consumer observation uses acquire semantics. The consumer releases a consumed slot through `tail`, which the producer observes before reuse.
- Cursors are aligned to `std.atomic.cache_line` to reduce false sharing. This is an architecture-informed estimate, not a guarantee about every processor's physical cache topology.
- `len` and `isEmpty` are advisory snapshots during concurrent operation, not synchronization primitives.

Batch `pushSlice` and `popSlice` operations amortize cursor publication across multiple elements and return exact partial-transfer counts. Queue operations do not allocate or use locks. Bounded algorithmic work does not imply that every platform's atomic instruction is lock-free.

## Arena contract

`Arena.init(backing_allocator, size)` obtains one backing byte slice. Later allocations are served from that slice.

- The arena is single-threaded; external synchronization is required if shared.
- Alignment is computed from the absolute backing address, so over-aligned requests work even when the backing slice has only byte alignment.
- Exhaustion returns `error.OutOfMemory`.
- Individual `free`, `resize`, and `remap` do not reclaim or move memory.
- `reset` invalidates every prior allocation logically; it does not clear memory.
- Keep the `Arena` at a stable address after calling `allocator()`, because the returned allocator stores a pointer to the arena.
- Do not use the allocator or its allocations after `deinit`.

```zig
const std = @import("std");
const ringbuf = @import("ringbuf");

var arena = try ringbuf.Arena.init(std.heap.page_allocator, 4096);
defer arena.deinit();

const allocator = arena.allocator();
const bytes = try allocator.alignedAlloc(u8, .@"64", 128);
@memset(bytes, 0xAA);

arena.reset();
```

## Validation and benchmarks

```sh
zig fmt --check build.zig src/root.zig src/main.zig
zig build test
zig build bench -Doptimize=fast
zig build -Doptimize=safe
```

CI runs formatting, unit tests, an optimized benchmark, and a ReleaseSafe build with Zig 0.17.1. The benchmark reports a single-thread queue roundtrip, a real two-thread SPSC transfer, and arena allocation/reset cost. It is a local microbenchmark, not a cross-machine performance comparison.

## Scope

No MPSC/MPMC semantics, dynamic growth, per-item reclamation, concurrent arena allocation, or fixed nanoseconds-per-operation guarantee.

## License

See [LICENSE](LICENSE).
