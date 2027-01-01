# zig-ringbuf

[![CI](https://github.com/vantacorehq/zig-ringbuf/actions/workflows/ci.yml/badge.svg)](https://github.com/vantacorehq/zig-ringbuf/actions/workflows/ci.yml) ![Zig 0.17.1](https://img.shields.io/badge/Zig-0.17.1-F7A41D?logo=zig&logoColor=white) ![License: MIT](https://img.shields.io/badge/License-MIT-8A7BDA)

<p align="center">
  <img src="docs/architecture.svg" alt="Bounded SPSC data path" width="100%">
</p>
Two dependency-free Zig primitives: a bounded SPSC ring buffer and a caller-backed bump arena.

The queue provides bounded producer/consumer operations with acquire/release publication. The arena provides aligned allocation from a caller-selected backing region.

## Requirements

- Zig 0.17.1 (the CI compatibility target).
- No third-party packages or runtime dependencies.

Zig is pre-1.0; compiler and standard-library APIs can change between releases. Use the pinned compiler version when reproducing CI results.

## Package layout

- `src/root.zig` — importable library module and unit tests.
- `src/main.zig` — benchmark executable.
- `build.zig` and `build.zig.zon` — build and package definitions.
- [Concurrency contract](docs/CONCURRENCY.md) — queue memory-ordering and ownership rules.

## Add as a dependency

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

## SPSC queue

```zig
const ringbuf = @import("ringbuf");

var queue = ringbuf.RingBuffer(u64, 1024).init();
if (!queue.push(42)) return error.QueueFull;
const value = queue.pop(); // ?u64

const batch = [_]u64{ 10, 11, 12, 13 };
const accepted = queue.pushSlice(&batch);

var output: [8]u64 = undefined;
const received = queue.popSlice(&output);
_ = .{ value, accepted, received };
```

The queue contract is single-producer/single-consumer:

- Capacity is a power of two and at least 2; all slots are usable.
- Exactly one producer may call `push` and one consumer may call `pop`. MPSC and MPMC use is unsupported.
- Producer publication uses a release store to `head`; the consumer observes it with acquire semantics.
- The consumer releases a consumed slot through `tail`, which the producer observes before reuse.
- `pushSlice` and `popSlice` return exact partial-transfer counts.
- `len` and `isEmpty` are advisory snapshots during concurrent operation, not synchronization primitives.

The queue does not allocate or use locks. Bounded algorithmic work does not guarantee that every platform implements the underlying atomic instruction as lock-free.

## Arena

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

The arena obtains one backing byte slice. Subsequent allocations come from that slice.

- Single-threaded; use external synchronization if shared.
- Alignment is computed from the absolute backing address.
- Exhaustion returns `error.OutOfMemory`.
- Individual `free`, `resize`, and `remap` do not reclaim or move memory.
- `reset` invalidates prior allocations logically but does not clear memory.
- Keep the `Arena` at a stable address after calling `allocator()`; the returned allocator stores a pointer to it.
- Do not use the allocator or its allocations after `deinit`.

## Validation and benchmarks

```sh
zig fmt --check build.zig src/root.zig src/main.zig
zig build test
zig build bench -Doptimize=fast
zig build -Doptimize=safe
```

CI runs formatting, unit tests, an optimized benchmark, and a ReleaseSafe build with Zig 0.17.1. The benchmark reports single-item queue roundtrips with 51-sample p50/p99 latency, 32-item batch enqueue/dequeue throughput, a two-thread SPSC transfer, and arena allocation/reset cost. The p99 is the maximum of 51 rounds and is a local microbenchmark estimate, not a production SLO percentile. The test suite also runs a million-item concurrent batch-transfer sequence check across repeated cursor wraparound. Results are local microbenchmarks, not cross-machine performance comparisons.

## License

See [LICENSE](LICENSE).
