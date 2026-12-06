<p align="center">
  <img src="./banner.svg" alt="zig-ringbuf project banner" width="100%">
</p>

# zig-ringbuf

A small, dependency-free Zig library containing two deliberately separate
primitives:

- a bounded **SPSC ring buffer** with acquire/release publication and cache-line
  separated cursors;
- a caller-backed **bump arena allocator** with absolute-address alignment.

This is not an MPSC/MPMC queue, a general-purpose allocator, or a claim of
universal lock-free progress. The queue operations have bounded algorithmic work and contain no retry loops.
This does not guarantee that the platform's atomic instructions are lock-free.

## Requirements

- Zig **0.17.1** (pinned in CI; the project targets this stable release).
- No third-party packages or runtime dependencies.

Zig is pre-1.0 and its standard library/build APIs can change between releases.
The compiler version is therefore an explicit compatibility target, not an
arbitrary legacy pin.

## Package layout

- `src/root.zig` — importable library module and unit tests.
- `src/main.zig` — benchmark executable only.
- `build.zig` / `build.zig.zon` — package and build definitions.

## Add as a dependency

Fetch the package and let Zig calculate its content hash:

```sh
zig fetch --save https://github.com/vantacorehq/zig-ringbuf/archive/refs/heads/main.tar.gz
```

Then import the module in your consumer's build script:

```zig
const dep = b.dependency("zig_ringbuf", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("ringbuf", dep.module("ringbuf"));
```

Use it from Zig source:

```zig
const ringbuf = @import("ringbuf");

var queue = ringbuf.RingBuffer(u64, 1024).init();
if (!queue.push(42)) return error.QueueFull;
const value = queue.pop(); // ?u64
```

## Ring buffer contract

`RingBuffer(T, capacity)` is a bounded single-producer/single-consumer FIFO.

- `capacity` must be a power of two and at least 2.
- **All slots are usable.** Full is detected when the wrapping distance between monotonically increasing
  cursors is at least the capacity (including stale cursor observations); slot
  selection uses a power-of-two mask.
- Exactly one producer may call `push`, and exactly one consumer may call
  `pop`. Multiple producers or consumers are unsupported.
- The producer publishes a written slot with a release store to `head`; the
  consumer observes it with an acquire load. The consumer releases a consumed
  slot through `tail`, which the producer observes with acquire semantics
  before reusing that slot.
- Each cursor is aligned to `std.atomic.cache_line` to avoid placing the
  independently written producer and consumer cursors on the same cache line.
  This is an architecture-informed estimate, not a promise about every
  processor's physical cache topology.
- `len` and `isEmpty` are advisory snapshots during concurrent operation;
  they are not synchronization primitives.
- The queue uses wrapping `usize` cursors. Correctness relies on the bounded
  occupancy invariant (the producer cannot get more than `capacity` ahead).

The queue does not allocate memory and does not use locks.

## Arena contract

`Arena.init(backing_allocator, size)` obtains one backing byte slice.
Subsequent allocations are served from that slice.

- The arena is **single-threaded**; external synchronization is required if
  shared between threads.
- Alignment is computed from the absolute backing address, not merely the
  offset, so over-aligned requests are valid even when the backing slice itself
  has only byte alignment.
- Allocation failure is reported as `error.OutOfMemory`.
- Individual `free`, `resize`, and `remap` requests do not reclaim or move
  memory. Use `reset` to invalidate all allocations, or `deinit` to release
  the backing allocation.
- `reset` does not clear memory. All pointers/slices returned before reset
  become invalid for the caller's logical lifetime.
- Keep the `Arena` at a stable address after calling `allocator()`: the
  returned allocator stores a pointer to the arena object.
- The caller must not use the arena allocator or its allocations after
  `deinit`.

Example:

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

## Validation

```sh
zig fmt --check build.zig src/root.zig src/main.zig
zig build test
zig build bench -Doptimize=fast
zig build -Doptimize=safe
```

CI runs formatting, unit tests, an optimized benchmark, and a ReleaseSafe build
with Zig 0.17.1.

The benchmark reports a single-thread queue roundtrip, a real two-thread SPSC
transfer, and arena allocation/reset cost. It is a local microbenchmark, not a
cross-machine performance claim. It does not compare against another queue or
allocator, so its output is not evidence of superiority over alternatives. For meaningful comparisons, pin the compiler, optimization mode,
machine, CPU governor, and workload; run multiple samples and compare against
a baseline implementation.

## Scope and non-goals

This package intentionally keeps the API small. It does not promise MPMC
semantics, dynamic growth, per-item reclamation, concurrent arena allocation,
or a fixed nanoseconds-per-operation result.
